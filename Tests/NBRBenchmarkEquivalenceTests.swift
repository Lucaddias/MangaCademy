import Foundation
import Network
import Testing
@testable import MihonReader

@Suite(.serialized)
struct NBRBenchmarkEquivalenceTests {
    // MARK: - Rastreamento de fase no NetworkUsageMeter

    @Test func meterSeparatesPriorPhaseLeakAndTrailingTasks() {
        let meter = NetworkUsageMeter()
        let t0 = Date(timeIntervalSince1970: 1_000)
        let phaseStart = t0.addingTimeInterval(10)
        let bodyEnd = t0.addingTimeInterval(15)
        let afterBody = t0.addingTimeInterval(16)

        meter.beginPhase(at: phaseStart)
        meter.markPhaseBodyEnded(at: bodyEnd)

        // Tarefa iniciada na fase anterior (t0 + 2s < phaseStart) chegando durante esta fase.
        var leaked = NetworkUsageTotals()
        leaked.requests = 1
        leaked.sent = 200
        leaked.received = 10_000
        meter.record(leaked, category: .cover, host: "files.catbox.moe", taskStartedAt: t0.addingTimeInterval(2), recordedAt: t0.addingTimeInterval(12))

        // Tarefa desta fase cujo callback chegou após o corpo encerrar.
        var trailing = NetworkUsageTotals()
        trailing.requests = 1
        trailing.sent = 100
        trailing.received = 2_500
        meter.record(trailing, category: .catalog, host: "nexustoons.com", taskStartedAt: phaseStart.addingTimeInterval(1), recordedAt: afterBody)

        let delayed = meter.delayedMetricsSnapshot()
        #expect(delayed.priorPhaseTasks == 1)
        #expect(delayed.priorPhaseBytes == 10_200)
        #expect(delayed.priorPhaseByCategory["cover"]?.total == 10_200)
        #expect(delayed.priorPhaseHosts["files.catbox.moe"] == 10_200)
        #expect(delayed.trailingTasks == 1)
        #expect(delayed.trailingBytes == 2_600)
        #expect(meter.total.total == 12_800)
        #expect(meter.activitySnapshot().events == 2)
        #expect(meter.activitySnapshot().lastActivityAt == afterBody)

        // Nova fase isola completamente a anterior.
        meter.beginPhase(at: t0.addingTimeInterval(30))
        #expect(meter.total == NetworkUsageTotals())
        #expect(meter.delayedMetricsSnapshot() == NetworkUsageDelayedMetrics())
        #expect(meter.activitySnapshot().events == 0)

        meter.reset()
        #expect(meter.activitySnapshot().lastActivityAt == nil)
    }

    @Test func realLoopbackDelayedRequestIsClassifiedAsPriorPhaseLeak() async throws {
        let server = try DelayedLoopbackHTTPServer(delaySeconds: 0.35, bodySize: 4096)
        defer { server.stop() }

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let meter = NetworkUsageMeter()
        meter.beginPhase(at: Date())

        var request = URLRequest(url: server.url(path: "/delayed.bin"))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = Task {
            try await session.data(for: request, delegate: meter.delegate(for: .cover))
        }

        // Espera a conexão ser aceita no servidor para garantir taskStartedAt < phase2Start.
        try await server.waitUntilAccepted()
        try await Task.sleep(for: .milliseconds(30))
        meter.beginPhase(at: Date())

        let (data, _) = try await task.value
        #expect(data.count == 4096)

        // Métricas do URLSessionTaskDelegate chegam assincronamente logo após a resposta.
        let deadline = ContinuousClock.now + .seconds(3)
        while meter.activitySnapshot().events == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        let totals = meter.total
        let delayed = meter.delayedMetricsSnapshot()
        let inPhaseTotal = max(0, totals.total - delayed.priorPhaseBytes)
        #expect(totals.received >= 4096)
        #expect(delayed.priorPhaseTasks == 1)
        #expect(delayed.priorPhaseBytes == totals.total)
        #expect(delayed.priorPhaseByCategory["cover"]?.total == totals.total)
        #expect(inPhaseTotal == 0)
    }

    // MARK: - Comparador e equivalência

    @Test func equivalentSamplesComputeCleanDeltas() throws {
        let base = makeReport(exploreSourceCounts: ["mangadex": 18, "nexustoons": 22, "namicomi": 4, "comick": 16], exploreBytes: 20_000_000)
        let cand = makeReport(exploreSourceCounts: ["mangadex": 18, "nexustoons": 22, "namicomi": 4, "comick": 16], exploreBytes: 11_000_000)

        let comparison = NBRBenchmarkComparator.compare(baseline: base, candidate: cand)
        #expect(comparison.equivalence.status == .equivalent)
        #expect(comparison.equivalence.exploreWorkOverlap == 1.0)
        #expect(comparison.equivalence.libraryWorkOverlap == 1.0)
        #expect(comparison.totalBaseline > comparison.totalCandidate)
        #expect(comparison.totalDeltaPercent < -20.0)
        let p1 = try #require(comparison.phaseComparisons.first { $0.name == "1-explorar" })
        #expect(p1.baselineBytesPerWork == Int64(20_000_000 / 60))
        #expect(p1.candidateBytesPerWork == Int64(11_000_000 / 60))
        #expect(p1.baselineBytesPerCover == Int64(19_000_000 / 60))
        #expect(p1.candidateBytesPerCover == Int64(10_000_000 / 60))
        let p4 = try #require(comparison.phaseComparisons.first { $0.name == "4-ler-capitulo" })
        #expect(p4.baselineBytesPerPage == Int64(10_000_000 / 12))
    }

    @Test func sourceMixDistortionMarksNotEquivalent() {
        let base = makeReport(exploreSourceCounts: ["mangadex": 20, "nexustoons": 20, "namicomi": 4, "comick": 16])
        let skewed = makeReport(exploreSourceCounts: ["mangadex": 12, "nexustoons": 12, "namicomi": 20, "comick": 16])

        let assessment = NBRBenchmarkComparator.assessEquivalence(baseline: base, candidate: skewed)
        #expect(assessment.status == .notEquivalent)
        #expect(assessment.maxSourceDeltaSource == "namicomi")
        #expect(assessment.maxSourceDelta == 16)
        #expect(assessment.reasons.contains { $0.contains("namicomi") })
    }

    @Test func differentWorkOrChapterMarksNotEquivalent() {
        let base = makeReport()
        let otherWork = makeReport(openedWorkId: "comick:/outra-obra")
        let otherChapter = makeReport(readChapterId: "mangadex:cap-999")

        #expect(NBRBenchmarkComparator.assessEquivalence(baseline: base, candidate: otherWork).status == .notEquivalent)
        #expect(NBRBenchmarkComparator.assessEquivalence(baseline: base, candidate: otherChapter).status == .notEquivalent)
    }

    @Test func coverOrPageFailureDropMarksNotEquivalent() {
        let base = makeReport(exploreCoversSucceeded: 60, pagesSucceeded: 12)
        let failedCovers = makeReport(exploreCoversSucceeded: 45, pagesSucceeded: 12)
        let failedPages = makeReport(exploreCoversSucceeded: 60, pagesSucceeded: 9)

        #expect(NBRBenchmarkComparator.assessEquivalence(baseline: base, candidate: failedCovers).status == .notEquivalent)
        #expect(NBRBenchmarkComparator.assessEquivalence(baseline: base, candidate: failedPages).status == .notEquivalent)
    }

    @Test func emptySearchInvalidatesTheSample() {
        let skippedSearch = makeReport(searchWorksCount: 0)
        let validity = NBRBenchmarkComparator.assessValidity(skippedSearch)
        #expect(!validity.isValid)
        #expect(validity.issues.contains { $0.contains("2-buscar terminou sem resultados") })
    }

    @Test func delayedTaskInPhase7DowngradesAndPreservesCleanInPhaseTotal() {
        let base = makeReport()
        let leaking = makeReport(
            phase7PriorCoverBytes: 1_714_757,
            phase7UnexpectedCover: true
        )

        let validity = NBRBenchmarkComparator.assessValidity(leaking)
        #expect(validity.phasesWithDelayedTasks.contains("7-atualizar-biblioteca-de-novo"))
        #expect(validity.unexpectedCategoriesByPhase["7-atualizar-biblioteca-de-novo"] == ["cover"])

        let comparison = NBRBenchmarkComparator.compare(baseline: base, candidate: leaking)
        #expect(comparison.equivalence.status == .partiallyComparable)
        #expect(comparison.equivalence.delayedPhases.contains("7-atualizar-biblioteca-de-novo"))
        #expect(comparison.totalCandidate - comparison.inPhaseTotalCandidate == 1_714_757)
        #expect(comparison.inPhaseDeltaBytes == 0)
    }

    @Test func selectComparablePairsPrioritizesEquivalentAndLowestDistance() {
        let base = makeReport(exploreSourceCounts: ["mangadex": 20, "nexustoons": 20, "comick": 20])
        let exact = makeReport(exploreSourceCounts: ["mangadex": 20, "nexustoons": 20, "comick": 20])
        let partial = makeReport(
            exploreSourceCounts: ["mangadex": 20, "nexustoons": 20, "comick": 20],
            libraryWorkIds: ["lib:1", "lib:2", "lib:3", "lib:4", "lib:5", "lib:outro"]
        )
        let invalid = makeReport(exploreSourceCounts: ["mangadex": 5, "nexustoons": 5, "comick": 50])

        let ranked = NBRBenchmarkComparator.selectComparablePairs(
            baselines: [base],
            candidates: [invalid, partial, exact]
        )
        #expect(ranked.count == 3)
        #expect(ranked[0].equivalence.status == .equivalent)
        #expect(ranked[1].equivalence.status == .partiallyComparable)
        #expect(ranked[2].equivalence.status == .notEquivalent)
    }

    @Test func decodesLegacyV1AndDetectsPhase7CoverLeak() throws {
        // Formato idêntico ao gerado pelo c357161 (`baseline-run1.json`).
        let legacyJSON = """
        {
          "phases": [
            {"byCategory":{"catalog":{"cacheHits":0,"received":700000,"requests":30,"sent":7000},"cover":{"cacheHits":0,"received":8800000,"requests":93,"sent":9800}},"cacheHits":0,"name":"1-explorar","requests":123,"topHosts":{"img.nx-toons.xyz":5987080},"total":9516800},
            {"byCategory":{"catalog":{"cacheHits":3,"received":1000000,"requests":70,"sent":17000},"cover":{"cacheHits":0,"received":5000000,"requests":20,"sent":3000}},"cacheHits":3,"name":"2-buscar","requests":90,"topHosts":{"uploads.namicomi.com":4000000},"total":6020000},
            {"byCategory":{"catalog":{"cacheHits":0,"received":38000,"requests":4,"sent":700}},"cacheHits":0,"name":"3-abrir-obra","requests":4,"topHosts":{"api.mangadex.org":38700},"total":38700},
            {"byCategory":{"catalog":{"cacheHits":0,"received":2500,"requests":1,"sent":139},"page":{"cacheHits":0,"received":11700000,"requests":16,"sent":1600}},"cacheHits":0,"name":"4-ler-capitulo","requests":17,"topHosts":{"cmdxd98sb0x3yprd.mangadex.network":11701600},"total":11704239},
            {"byCategory":{"catalog":{"cacheHits":0,"received":540000,"requests":6,"sent":297}},"cacheHits":0,"name":"5-atualizar-biblioteca","requests":6,"topHosts":{"nexustoons.com":540297},"total":540297},
            {"byCategory":{"catalog":{"cacheHits":1,"received":220000,"requests":16,"sent":3500},"cover":{"cacheHits":0,"received":1300000,"requests":3,"sent":700}},"cacheHits":1,"name":"6-reabrir-explorar","requests":19,"topHosts":{"blogger.googleusercontent.com":900000},"total":1524200},
            {"byCategory":{"catalog":{"cacheHits":6,"received":540000,"requests":6,"sent":297},"cover":{"cacheHits":0,"received":1714757,"requests":2,"sent":612}},"cacheHits":6,"name":"7-atualizar-biblioteca-de-novo","requests":8,"topHosts":{"files.catbox.moe":1003165,"nexustoons.com":540297},"total":2255666}
          ],
          "total": 31599902
        }
        """

        let report = try JSONDecoder().decode(NBRBenchmarkReport.self, from: Data(legacyJSON.utf8))
        #expect(report.schemaVersion == 1)
        #expect(report.inPhaseTotal == report.total)
        #expect(report.workload == nil)

        let validity = NBRBenchmarkComparator.assessValidity(report)
        #expect(!validity.isCompleteTelemetry)
        #expect(validity.isValid)
        #expect(validity.unexpectedCategoriesByPhase["7-atualizar-biblioteca-de-novo"] == ["cover"])
        #expect(validity.phasesWithDelayedTasks == ["7-atualizar-biblioteca-de-novo"])

        let eq = NBRBenchmarkComparator.assessEquivalence(baseline: report, candidate: makeReport())
        #expect(eq.status == .notEquivalent)
        #expect(eq.reasons.contains { $0.contains("v1") })
    }

    // MARK: - Manifesto executável

    @Test func sampleManifestRoundTripReconstructsWorkAndChapter() throws {
        let ref = WorkSourceRef(
            sourceId: "mangadex",
            sourceName: "MangaDex",
            remoteUrl: "abc-123",
            title: "Solo Leveling",
            coverUrl: "https://uploads.mangadex.org/covers/abc-123/c.jpg",
            languages: ["pt-BR"]
        )
        let work = UnifiedWork(ref: ref, altTitles: ["Na Honjaman Level Up"], genres: ["Ação"])
        let chapter = SourceChapterItem(
            remoteUrl: "ch-1",
            name: "Capítulo 1",
            chapterNumber: 1,
            orderIndex: 0,
            language: "pt-BR",
            sourceId: "mangadex",
            mangaRemoteUrl: "abc-123"
        )
        let manifest = NBRSampleManifest(
            createdAt: "2026-12-09T23:00:00Z",
            searchQuery: "solo leveling",
            openedWork: PinnedWork(work: work),
            readChapter: PinnedChapter(chapter: chapter),
            libraryWorks: [PinnedWork(work: work)],
            exploreWorkIds: [work.id],
            exploreCovers: [PinnedCover(workId: work.id, sourceId: "mangadex", coverUrl: ref.coverUrl!, referer: nil)]
        )

        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(NBRSampleManifest.self, from: data)
        #expect(decoded == manifest)

        let restoredWork = decoded.openedWork?.toUnifiedWork()
        #expect(restoredWork?.id == work.id)
        #expect(restoredWork?.title == "Solo Leveling")
        #expect(restoredWork?.refs.count == 1)

        let restoredChapter = decoded.readChapter?.toSourceChapter()
        #expect(restoredChapter?.id == chapter.id)
        #expect(restoredChapter?.sourceId == "mangadex")
        #expect(restoredChapter?.chapterNumber == 1)
    }

    // MARK: - Helpers de construção de relatórios sintéticos

    private func makeReport(
        exploreSourceCounts: [String: Int] = ["mangadex": 20, "nexustoons": 20, "namicomi": 4, "comick": 16],
        exploreBytes: Int64 = 20_000_000,
        exploreCoversSucceeded: Int = 60,
        searchWorksCount: Int = 20,
        openedWorkId: String = "mangadex:solo",
        readChapterId: String = "mangadex:ch1",
        pagesSucceeded: Int = 12,
        libraryWorkIds: [String] = ["lib:1", "lib:2", "lib:3", "lib:4", "lib:5", "lib:6"],
        phase7PriorCoverBytes: Int64 = 0,
        phase7UnexpectedCover: Bool = false
    ) -> NBRBenchmarkReport {
        var exploreIds: [String] = []
        for source in exploreSourceCounts.keys.sorted() {
            for idx in 0..<exploreSourceCounts[source, default: 0] {
                exploreIds.append("\(source):work-\(idx)")
            }
        }

        func totals(received: Int64, requests: Int = 10) -> NetworkUsageTotals {
            var t = NetworkUsageTotals()
            t.requests = requests
            t.received = received
            return t
        }

        let exploreCoverBytes = max(0, exploreBytes - 1_000_000)
        let p1 = NBRBenchmarkPhase(
            name: "1-explorar",
            total: exploreBytes,
            inPhaseTotal: exploreBytes,
            requests: 120,
            cacheHits: 0,
            byCategory: ["catalog": totals(received: 1_000_000), "cover": totals(received: exploreCoverBytes, requests: 60)],
            topHosts: ["uploads.namicomi.com": exploreCoverBytes],
            workload: NBRPhaseWorkload(
                worksTarget: 60,
                worksCount: exploreIds.count,
                workIds: exploreIds,
                worksBySource: exploreSourceCounts,
                coversRequested: 60,
                coversSucceeded: exploreCoversSucceeded,
                coversFailed: 60 - exploreCoversSucceeded,
                bytesPerWork: exploreIds.isEmpty ? nil : exploreBytes / Int64(exploreIds.count),
                bytesPerCoverSucceeded: exploreCoversSucceeded > 0 ? exploreCoverBytes / Int64(exploreCoversSucceeded) : nil
            ),
            delayed: NBRPhaseDelayed()
        )
        let p2 = NBRBenchmarkPhase(
            name: "2-buscar",
            total: 6_000_000,
            inPhaseTotal: 6_000_000,
            requests: 80,
            cacheHits: 3,
            byCategory: ["catalog": totals(received: 1_000_000), "cover": totals(received: 5_000_000)],
            topHosts: [:],
            workload: NBRPhaseWorkload(
                worksTarget: 20,
                worksCount: searchWorksCount,
                workIds: (0..<searchWorksCount).map { "search:\($0)" },
                worksBySource: ["mangadex": 10, "nexustoons": 10],
                coversRequested: searchWorksCount,
                coversSucceeded: searchWorksCount
            ),
            delayed: NBRPhaseDelayed()
        )
        let p3 = NBRBenchmarkPhase(
            name: "3-abrir-obra",
            total: 40_000,
            inPhaseTotal: 40_000,
            requests: 4,
            cacheHits: 0,
            byCategory: ["catalog": totals(received: 40_000, requests: 4)],
            topHosts: [:],
            workload: NBRPhaseWorkload(worksTarget: 1, worksCount: 1, workIds: [openedWorkId], sourcesLoaded: 2, chaptersFound: 150),
            delayed: NBRPhaseDelayed()
        )
        let p4 = NBRBenchmarkPhase(
            name: "4-ler-capitulo",
            total: 10_002_000,
            inPhaseTotal: 10_002_000,
            requests: 17,
            cacheHits: 0,
            byCategory: ["catalog": totals(received: 2_000, requests: 1), "page": totals(received: 10_000_000, requests: 16)],
            topHosts: [:],
            workload: NBRPhaseWorkload(
                chapterId: readChapterId,
                chapterSourceId: "mangadex",
                chapterNumber: 1,
                chapterLanguage: "pt-BR",
                chapterTotalPages: 20,
                pagesRequested: 12,
                pagesSucceeded: pagesSucceeded,
                pagesFailed: 12 - pagesSucceeded,
                bytesPerPageSucceeded: pagesSucceeded > 0 ? 10_000_000 / Int64(pagesSucceeded) : nil
            ),
            delayed: NBRPhaseDelayed()
        )
        let p5 = NBRBenchmarkPhase(
            name: "5-atualizar-biblioteca",
            total: 500_000,
            inPhaseTotal: 500_000,
            requests: 6,
            cacheHits: 0,
            byCategory: ["catalog": totals(received: 500_000, requests: 6)],
            topHosts: [:],
            workload: NBRPhaseWorkload(worksTarget: 6, worksCount: libraryWorkIds.count, workIds: libraryWorkIds, sourcesLoaded: 6, chaptersFound: 300),
            delayed: NBRPhaseDelayed()
        )
        let p6 = NBRBenchmarkPhase(
            name: "6-reabrir-explorar",
            total: 1_500_000,
            inPhaseTotal: 1_500_000,
            requests: 20,
            cacheHits: 1,
            byCategory: ["catalog": totals(received: 300_000), "cover": totals(received: 1_200_000)],
            topHosts: [:],
            workload: NBRPhaseWorkload(worksTarget: 60, worksCount: exploreIds.count, workIds: exploreIds, worksBySource: exploreSourceCounts, coversRequested: 60, coversCacheHits: 55, coversSucceeded: 60),
            delayed: NBRPhaseDelayed()
        )

        var p7Categories: [String: NetworkUsageTotals] = ["catalog": totals(received: 500_000, requests: 6)]
        if phase7PriorCoverBytes > 0 {
            p7Categories["cover"] = totals(received: phase7PriorCoverBytes, requests: 2)
        }
        let p7Delayed = NBRPhaseDelayed(
            priorPhaseTasks: phase7PriorCoverBytes > 0 ? 2 : 0,
            priorPhaseBytes: phase7PriorCoverBytes,
            priorPhaseByCategory: phase7PriorCoverBytes > 0 ? ["cover": totals(received: phase7PriorCoverBytes, requests: 2)] : [:],
            unexpectedCategories: phase7UnexpectedCover ? ["cover"] : [],
            hasDelayedTasks: phase7PriorCoverBytes > 0 || phase7UnexpectedCover,
            settledCleanly: phase7PriorCoverBytes == 0 && !phase7UnexpectedCover
        )
        let p7 = NBRBenchmarkPhase(
            name: "7-atualizar-biblioteca-de-novo",
            total: 500_000 + phase7PriorCoverBytes,
            inPhaseTotal: 500_000,
            requests: 6,
            cacheHits: 6,
            byCategory: p7Categories,
            topHosts: [:],
            workload: NBRPhaseWorkload(worksTarget: 6, worksCount: libraryWorkIds.count, workIds: libraryWorkIds, sourcesLoaded: 6, chaptersFound: 300),
            delayed: p7Delayed
        )

        let identity = NBRWorkloadIdentity(
            exploreWorkIds: exploreIds,
            exploreWorksBySource: exploreSourceCounts,
            exploreSourceRefsBySource: exploreSourceCounts,
            searchWorkIds: (0..<searchWorksCount).map { "search:\($0)" },
            openedWorkId: openedWorkId,
            openedWorkTitle: "Obra Teste",
            openedWorkSourceIds: ["mangadex", "nexustoons"],
            readChapterId: readChapterId,
            readChapterSourceId: "mangadex",
            readChapterNumber: 1,
            readChapterLanguage: "pt-BR",
            readChapterTotalPages: 20,
            libraryWorkIds: libraryWorkIds,
            libraryWorksBySource: ["nexustoons": 6],
            reopenExploreWorkIds: exploreIds,
            reopenExploreWorksBySource: exploreSourceCounts,
            reopenOverlapWithExplore: 1.0
        )

        return NBRBenchmarkReport(
            schemaVersion: 2,
            workload: identity,
            phases: [p1, p2, p3, p4, p5, p6, p7]
        )
    }
}

/// Servidor HTTP/1.1 local em 127.0.0.1 que segura a resposta por `delaySeconds` para gerar
/// métricas reais de `URLSessionTaskMetrics` em tarefas iniciadas numa fase anterior.
private final class DelayedLoopbackHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "DelayedLoopbackHTTPServer")
    private let lock = NSLock()
    private var port: UInt16 = 0
    private let delaySeconds: Double
    private let body: Data
    private var accepted = false
    private var acceptedContinuations: [CheckedContinuation<Void, Never>] = []
    private var activeConnections: [NWConnection] = []

    init(delaySeconds: Double, bodySize: Int) throws {
        self.delaySeconds = delaySeconds
        self.body = Data(repeating: 0x41, count: bodySize)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        self.listener = try NWListener(using: params)

        let readySem = DispatchSemaphore(value: 0)
        var readyError: Error?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                readySem.signal()
            case .failed(let error):
                readyError = error
                readySem.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)

        guard readySem.wait(timeout: .now() + 5) == .success else {
            listener.cancel()
            throw CancellationError()
        }
        if let readyError {
            listener.cancel()
            throw readyError
        }
        guard let boundPort = listener.port?.rawValue else {
            listener.cancel()
            throw CancellationError()
        }
        self.port = boundPort
    }

    func url(path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    func waitUntilAccepted() async throws {
        let alreadyAccepted = lock.withLock { accepted }
        if alreadyAccepted { return }
        await withCheckedContinuation { continuation in
            let resumeImmediately: Bool = lock.withLock {
                if accepted { return true }
                acceptedContinuations.append(continuation)
                return false
            }
            if resumeImmediately { continuation.resume() }
        }
    }

    func stop() {
        listener.cancel()
        let conns = lock.withLock {
            let current = activeConnections
            activeConnections.removeAll()
            return current
        }
        for c in conns { c.cancel() }
    }

    private func handle(_ connection: NWConnection) {
        lock.withLock {
            activeConnections.append(connection)
            accepted = true
            let waiting = acceptedContinuations
            acceptedContinuations.removeAll()
            for cont in waiting { cont.resume() }
        }
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, _, _ in
            guard let self else { return }
            self.queue.asyncAfter(deadline: .now() + self.delaySeconds) {
                let header = "HTTP/1.1 200 OK\r\nContent-Length: \(self.body.count)\r\nContent-Type: application/octet-stream\r\nConnection: close\r\n\r\n"
                var payload = Data(header.utf8)
                payload.append(self.body)
                connection.send(content: payload, completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
    }
}
