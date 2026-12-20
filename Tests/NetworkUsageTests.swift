import Foundation
import Testing
@testable import MihonReader

/// NBR (neon byte reduction): medidor de bytes e cenário fixo de uso com rede real.
struct NetworkUsageMeterTests {
    @Test func sumsByCategoryAndHost() {
        let meter = NetworkUsageMeter()
        var a = NetworkUsageTotals()
        a.requests = 1
        a.sent = 100
        a.received = 1_000
        var b = NetworkUsageTotals()
        b.requests = 2
        b.cacheHits = 1
        b.sent = 50
        b.received = 4_000
        meter.record(a, category: .catalog, host: "a.example")
        meter.record(b, category: .catalog, host: "b.example")
        meter.record(a, category: .cover, host: "a.example")

        let byCategory = meter.snapshot()
        #expect(byCategory[.catalog]?.requests == 3)
        #expect(byCategory[.catalog]?.cacheHits == 1)
        #expect(byCategory[.catalog]?.total == 5_150)
        #expect(byCategory[.cover]?.total == 1_100)
        #expect(meter.hostSnapshot()["a.example"]?.total == 2_200)
        #expect(meter.total.total == 6_250)

        meter.reset()
        #expect(meter.snapshot().isEmpty)
        #expect(meter.total == NetworkUsageTotals())
    }

    @Test func ignoresEmptyRecords() {
        let meter = NetworkUsageMeter()
        meter.record(NetworkUsageTotals(), category: .page, host: nil)
        #expect(meter.snapshot().isEmpty)
    }

    @Test func reusesTaskDelegatePerCategory() {
        let meter = NetworkUsageMeter()
        let first = meter.delegate(for: .cover) as AnyObject
        let second = meter.delegate(for: .cover) as AnyObject
        let other = meter.delegate(for: .page) as AnyObject
        #expect(first === second)
        #expect(first !== other)
    }
}

/// Cenário NBR com rede real. Roda só com `TEST_RUNNER_NBR_LIVE=1` (o xcodebuild repassa como `NBR_LIVE`).
///
/// Fases, na ordem de um uso típico:
/// 1. Explorar (Populares) até 60 obras na grade, com as capas;
/// 2. Buscar um título até 20 resultados, com as capas;
/// 3. Abrir a primeira obra encontrada (todas as fontes dela);
/// 4. Ler 12 páginas de um capítulo com o pré-carregamento padrão (4 à frente);
/// 5. Atualizar uma biblioteca de 6 obras (igual ao `LibraryUpdater`);
/// 6. Reabrir o Explorar (caches quentes);
/// 7. Atualizar a biblioteca de novo (caches quentes).
///
/// Registra identidade da carga, sucesso de capas/páginas e tarefas atrasadas (`schemaVersion: 2`),
/// e aceita manifesto executável via `NBR_MANIFEST_WRITE` / `NBR_MANIFEST_READ` / `NBR_MANIFEST_PIN_COVERS`.
/// Imprime `NBR_RESULT {json}` e grava o JSON no caminho de `NBR_OUTPUT`.
@MainActor
@Suite(.serialized)
struct NBRLiveBenchmark {
    nonisolated static var isLive: Bool { ProcessInfo.processInfo.environment["NBR_LIVE"] == "1" }

    private let meter = NetworkUsageMeter.shared
    private let filter = LanguageFilter.portuguese

    private var settleQuietSeconds: Double {
        Self.envDouble("NBR_SETTLE_QUIET_SECONDS", default: 2.0)
    }

    private var settleMaxSeconds: Double {
        Self.envDouble("NBR_SETTLE_MAX_SECONDS", default: 12.0)
    }

    private static func envDouble(_ key: String, default fallback: Double) -> Double {
        guard let raw = ProcessInfo.processInfo.environment[key], let value = Double(raw), value >= 0 else {
            return fallback
        }
        return value
    }

    @Test(.enabled(if: NBRLiveBenchmark.isLive), .timeLimit(.minutes(15)))
    func liveScenario() async throws {
        let env = ProcessInfo.processInfo.environment
        let manifestReadPath = env["NBR_MANIFEST_READ"]
        let manifestWritePath = env["NBR_MANIFEST_WRITE"]
        let pinCovers = env["NBR_MANIFEST_PIN_COVERS"] == "1"
        let dataSaver = env["NBR_DATA_SAVER"] == "1"
        let configuredPreload: Int
        if let rawPreload = env["NBR_READER_PRELOAD"] {
            configuredPreload = try #require(Int(rawPreload))
            try #require((0...10).contains(configuredPreload))
        } else {
            configuredPreload = 4
        }
        let preload = ReaderPreloadPolicy.pagesAhead(
            setting: configuredPreload, onlyOnWifi: false, onWifi: true, dataSaver: dataSaver
        )

        var loadedManifest: NBRSampleManifest?
        if let manifestReadPath {
            let data = try Data(contentsOf: URL(fileURLWithPath: manifestReadPath))
            loadedManifest = try JSONDecoder().decode(NBRSampleManifest.self, from: data)
        }

        let searchQuery = env["NBR_QUERY"] ?? loadedManifest?.searchQuery ?? "solo leveling"
        let catalogSourceID = env["NBR_CATALOG_SOURCE"]
        let catalogSources = SourceRouter.shared.catalogSources(for: filter).map(\.id).sorted()
        if let catalogSourceID {
            try #require(catalogSources.contains(catalogSourceID), "Fonte fora do catálogo deste cenário")
        }
        let manifestMode: String
        if loadedManifest != nil {
            manifestMode = pinCovers ? "read+pin-covers" : "read"
        } else if manifestWritePath != nil {
            manifestMode = "write"
        } else {
            manifestMode = "none"
        }

        // Começa do zero, como um app recém-instalado.
        URLCache.shared.removeAllCachedResponses()
        HTTPClient.shared.clearCache()
        ImageCache.shared.clearCache()
        MetadataCache.shared.clear()
        meter.reset()

        let runEnvironment = NBRRunEnvironment(
            query: searchQuery,
            languageFilter: "pt-BR",
            settleQuietSeconds: settleQuietSeconds,
            settleMaxSeconds: settleMaxSeconds,
            manifestMode: manifestMode,
            catalogSources: catalogSourceID.map { [$0] } ?? catalogSources,
            dataSaverEnabled: dataSaver,
            readerPreload: preload
        )

        var phases: [NBRBenchmarkPhase] = []
        let feed = CatalogFeed()
        var explored: [UnifiedWork] = []
        var found: [UnifiedWork] = []
        var pinnedExploreCovers: [PinnedCover] = []

        let p1 = await measure("1-explorar") {
            let coversOverride = pinCovers ? (loadedManifest?.exploreCovers ?? []) : []
            let result = await browse(feed, mode: .popular, target: 60, pinnedCovers: coversOverride, sourceID: catalogSourceID)
            explored = result.works
            pinnedExploreCovers = result.loadedCovers
            return result.workload
        }
        phases.append(p1)

        let p2 = await measure("2-buscar") {
            let result = await browse(feed, mode: .search(searchQuery), target: 20, pinnedCovers: [], sourceID: catalogSourceID)
            found = result.works
            return result.workload
        }
        phases.append(p2)

        let selectedWork = loadedManifest?.openedWork?.toUnifiedWork() ?? found.first ?? explored.first
        var loadedState: WorkLoadState?
        let p3 = await measure("3-abrir-obra") {
            guard let work = selectedWork else { return NBRPhaseWorkload() }
            let loader = WorkLoader(work: work, filter: filter)
            await loader.load()
            loadedState = loader.state
            return NBRPhaseWorkload(
                worksTarget: 1,
                worksCount: 1,
                workIds: [work.id],
                worksBySource: Self.countByPrimarySource([work]),
                sourcesLoaded: loader.state.loadedSourceCount,
                sourcesFailed: loader.state.failures.count + loader.state.blockedRefs.count,
                chaptersFound: loader.state.chapters.count
            )
        }
        phases.append(p3)

        var selectedChapter = loadedManifest?.readChapter?.toSourceChapter()
        var loadedPagesCount: Int?
        let p4 = await measure("4-ler-capitulo") {
            let result = await read(loadedState, fixedChapter: selectedChapter, pages: 12, preload: preload, dataSaver: dataSaver)
            selectedChapter = result.chapter
            loadedPagesCount = result.workload.chapterTotalPages
            return result.workload
        }
        phases.append(p4)

        let manifestLibrary = loadedManifest?.libraryWorks.compactMap { $0.toUnifiedWork() } ?? []
        let library = manifestLibrary.isEmpty ? Array(explored.prefix(6)) : manifestLibrary

        var synced: [String: [String: Date]] = [:]
        // Obras recém-adicionadas: o app guarda só o total até a lista ser realmente usada.
        let libraryAddedAt = Date()
        let p5 = await measure("5-atualizar-biblioteca") {
            let result = await updateLibrary(library, synced: [:], addedAt: libraryAddedAt)
            synced = result.synced
            return result.workload
        }
        phases.append(p5)

        var reopened: [UnifiedWork] = []
        let p6 = await measure("6-reabrir-explorar") {
            let coversOverride = pinCovers ? (loadedManifest?.exploreCovers ?? []) : []
            let result = await browse(feed, mode: .popular, target: 60, pinnedCovers: coversOverride, sourceID: catalogSourceID)
            reopened = result.works
            return result.workload
        }
        phases.append(p6)

        let p7 = await measure("7-atualizar-biblioteca-de-novo") {
            await updateLibrary(library, synced: synced, addedAt: libraryAddedAt).workload
        }
        phases.append(p7)

        let overlap = NBRBenchmarkComparator.jaccard(explored.map(\.id), reopened.map(\.id))
        let workloadIdentity = NBRWorkloadIdentity(
            exploreWorkIds: explored.map(\.id),
            exploreWorksBySource: Self.countByPrimarySource(explored),
            exploreSourceRefsBySource: Self.countAllRefsBySource(explored),
            searchWorkIds: found.map(\.id),
            openedWorkId: selectedWork?.id,
            openedWorkTitle: selectedWork?.title,
            openedWorkSourceIds: Array(Set((loadedState?.work.refs ?? selectedWork?.refs ?? []).map(\.sourceId))).sorted(),
            readChapterId: selectedChapter?.id,
            readChapterSourceId: selectedChapter?.sourceId,
            readChapterNumber: selectedChapter?.chapterNumber,
            readChapterLanguage: selectedChapter?.language,
            readChapterTotalPages: loadedPagesCount,
            libraryWorkIds: library.map(\.id),
            libraryWorksBySource: Self.countByPrimarySource(library),
            reopenExploreWorkIds: reopened.map(\.id),
            reopenExploreWorksBySource: Self.countByPrimarySource(reopened),
            reopenOverlapWithExplore: overlap
        )

        let delayedPhases = phases.filter {
            $0.delayed?.hasDelayedTasks == true || !($0.delayed?.unexpectedCategories.isEmpty ?? true)
        }.map(\.name)
        let delayedSummary = NBRDelayedSummary(
            phasesWithDelayedTasks: delayedPhases,
            totalPriorPhaseTasks: phases.reduce(0) { $0 + ($1.delayed?.priorPhaseTasks ?? 0) },
            totalPriorPhaseBytes: phases.reduce(0) { $0 + ($1.delayed?.priorPhaseBytes ?? 0) },
            totalTrailingTasks: phases.reduce(0) { $0 + ($1.delayed?.trailingTasks ?? 0) },
            totalTrailingBytes: phases.reduce(0) { $0 + ($1.delayed?.trailingBytes ?? 0) }
        )

        let isoNow = ISO8601DateFormatter().string(from: Date())
        let report = NBRBenchmarkReport(
            schemaVersion: 2,
            recordedAt: isoNow,
            environment: runEnvironment,
            workload: workloadIdentity,
            delayedSummary: delayedSummary,
            phases: phases
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(report)
        print("NBR_RESULT \(String(decoding: json, as: UTF8.self))")
        print("NBR_WORKLOAD explore=\(explored.count) reopen_overlap=\(Int((overlap * 100).rounded()))% chapter=\(workloadIdentity.readChapterId ?? "none") delayed_phases=\(delayedSummary.phasesWithDelayedTasks.count)")
        for phase in report.phases {
            let w = phase.workload ?? NBRPhaseWorkload()
            let delayedFlag = (phase.delayed?.hasDelayedTasks == true || !(phase.delayed?.unexpectedCategories.isEmpty ?? true)) ? 1 : 0
            print(
                "NBR_PHASE \(phase.name) \(ByteCountFormatter.string(fromByteCount: phase.total, countStyle: .binary)) " +
                "in_phase=\(ByteCountFormatter.string(fromByteCount: phase.inPhaseTotal, countStyle: .binary)) " +
                "req=\(phase.requests) cache=\(phase.cacheHits) works=\(w.worksCount) " +
                "covers=\(w.coversSucceeded)/\(w.coversRequested) pages=\(w.pagesSucceeded)/\(w.pagesRequested) delayed=\(delayedFlag)"
            )
        }
        print(
            "NBR_TOTAL \(report.total) (\(ByteCountFormatter.string(fromByteCount: report.total, countStyle: .binary))) " +
            "in_phase=\(report.inPhaseTotal) (\(ByteCountFormatter.string(fromByteCount: report.inPhaseTotal, countStyle: .binary)))"
        )

        if let path = env["NBR_OUTPUT"] {
            try json.write(to: URL(fileURLWithPath: path))
        }

        if let manifestWritePath {
            let manifest = NBRSampleManifest(
                createdAt: isoNow,
                searchQuery: searchQuery,
                openedWork: selectedWork.map(PinnedWork.init),
                readChapter: selectedChapter.map(PinnedChapter.init),
                libraryWorks: library.map(PinnedWork.init),
                exploreWorkIds: explored.map(\.id),
                exploreCovers: pinnedExploreCovers
            )
            let manifestEncoder = JSONEncoder()
            manifestEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let manifestData = try manifestEncoder.encode(manifest)
            try manifestData.write(to: URL(fileURLWithPath: manifestWritePath))
        }

        #expect(report.total > 0)
    }

    // MARK: - Medição e estabilização entre fases

    private func measure(_ name: String, _ body: () async -> NBRPhaseWorkload) async -> NBRBenchmarkPhase {
        let clock = ContinuousClock()
        let bodyStart = clock.now
        meter.beginPhase(at: Date())

        var workload = await body()

        let bodyEnd = clock.now
        meter.markPhaseBodyEnded(at: Date())
        let activeAtBodyEnd = await Self.runningImageSessionTaskCount()

        // Espera o tráfego residual assentar: sem novos eventos por `settleQuietSeconds` E sem
        // tarefas ativas na sessão de imagens, limitado por `settleMaxSeconds`.
        var lastEvents = meter.activitySnapshot().events
        var lastChange = clock.now
        while clock.now - bodyEnd < .seconds(settleMaxSeconds) {
            let currentEvents = meter.activitySnapshot().events
            if currentEvents != lastEvents {
                lastEvents = currentEvents
                lastChange = clock.now
            }
            let activeNow = await Self.runningImageSessionTaskCount()
            if clock.now - lastChange >= .seconds(settleQuietSeconds) && activeNow == 0 {
                break
            }
            try? await Task.sleep(for: .milliseconds(250))
        }

        let phaseEnd = clock.now
        let activeAtPhaseEnd = await Self.runningImageSessionTaskCount()
        let byCategory = meter.snapshot()
        let sum = byCategory.values.reduce(NetworkUsageTotals(), +)
        let hosts = meter.hostSnapshot().sorted { $0.value.total > $1.value.total }.prefix(8)
        let rawDelayed = meter.delayedMetricsSnapshot()

        let expected = NBRPhaseExpectations.expectedCategories(for: name)
        let categoryDict = Dictionary(uniqueKeysWithValues: byCategory.map { ($0.key.rawValue, $0.value) })
        let unexpectedCategories = categoryDict.compactMap { key, totals -> String? in
            guard !expected.contains(key), totals.total > 0 || totals.requests > 0 else { return nil }
            return key
        }.sorted()

        let hasDelayed = rawDelayed.priorPhaseTasks > 0
            || rawDelayed.trailingTasks > 0
            || activeAtPhaseEnd > 0
            || !unexpectedCategories.isEmpty
        let settledCleanly = activeAtPhaseEnd == 0 && rawDelayed.priorPhaseTasks == 0 && unexpectedCategories.isEmpty

        let delayed = NBRPhaseDelayed(
            priorPhaseTasks: rawDelayed.priorPhaseTasks,
            priorPhaseBytes: rawDelayed.priorPhaseBytes,
            priorPhaseByCategory: rawDelayed.priorPhaseByCategory,
            priorPhaseHosts: rawDelayed.priorPhaseHosts,
            trailingTasks: rawDelayed.trailingTasks,
            trailingBytes: rawDelayed.trailingBytes,
            activeURLSessionTasksAtBodyEnd: activeAtBodyEnd,
            activeURLSessionTasksAtPhaseEnd: activeAtPhaseEnd,
            unexpectedCategories: unexpectedCategories,
            hasDelayedTasks: hasDelayed,
            settledCleanly: settledCleanly
        )

        let inPhaseTotal = max(0, sum.total - rawDelayed.priorPhaseBytes)
        let netCoverBytes = max(
            0,
            (categoryDict["cover"]?.total ?? 0) - (rawDelayed.priorPhaseByCategory["cover"]?.total ?? 0)
        )
        let netPageBytes = max(
            0,
            (categoryDict["page"]?.total ?? 0) - (rawDelayed.priorPhaseByCategory["page"]?.total ?? 0)
        )

        if workload.worksCount > 0 {
            workload.bytesPerWork = inPhaseTotal / Int64(workload.worksCount)
        }
        if workload.coversSucceeded > 0 {
            workload.bytesPerCoverSucceeded = netCoverBytes / Int64(workload.coversSucceeded)
        }
        if workload.pagesSucceeded > 0 {
            workload.bytesPerPageSucceeded = netPageBytes / Int64(workload.pagesSucceeded)
        }

        let bodyMs = Self.milliseconds(between: bodyStart, and: bodyEnd)
        let settleMs = Self.milliseconds(between: bodyEnd, and: phaseEnd)
        let totalMs = Self.milliseconds(between: bodyStart, and: phaseEnd)

        return NBRBenchmarkPhase(
            name: name,
            total: sum.total,
            inPhaseTotal: inPhaseTotal,
            requests: sum.requests,
            cacheHits: sum.cacheHits,
            byCategory: categoryDict,
            topHosts: Dictionary(uniqueKeysWithValues: hosts.map { ($0.key, $0.value.total) }),
            durationMs: totalMs,
            bodyDurationMs: bodyMs,
            settleDurationMs: settleMs,
            workload: workload,
            delayed: delayed
        )
    }

    private static func milliseconds(between start: ContinuousClock.Instant, and end: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: end)
        let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
        return max(0, Int(ms.rounded()))
    }

    private static func runningImageSessionTaskCount() async -> Int {
        await withCheckedContinuation { continuation in
            ImageDiskStore.session.getAllTasks { tasks in
                let active = tasks.filter { $0.state == .running }.count
                continuation.resume(returning: active)
            }
        }
    }

    // MARK: - Fases

    private struct BrowseOutcome {
        let works: [UnifiedWork]
        let loadedCovers: [PinnedCover]
        let workload: NBRPhaseWorkload
    }

    /// Carrega o catálogo até `target` obras (ou 60 s) e as capas delas (ou as capas fixadas do manifesto).
    private func browse(
        _ feed: CatalogFeed,
        mode: CatalogFeed.Mode,
        target: Int,
        pinnedCovers: [PinnedCover],
        sourceID: String?
    ) async -> BrowseOutcome {
        feed.reset(filter: filter, mode: mode, sourceId: sourceID)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(60)
        while clock.now < deadline, feed.works.count < target, !feed.isExhausted {
            try? await Task.sleep(for: .milliseconds(250))
        }
        // A fila pode esgotar antes da publicação final de obras, agrupada em 150 ms.
        if feed.isExhausted && feed.works.count < target {
            try? await Task.sleep(for: .milliseconds(250))
        }
        let works = Array(feed.works.prefix(target))
        // Para as consultas que ainda estão em andamento (fonte inexistente = fila vazia).
        feed.reset(filter: filter, mode: mode, sourceId: "nbr.stop")

        let coversToLoad: [PinnedCover]
        if !pinnedCovers.isEmpty {
            coversToLoad = pinnedCovers
        } else {
            coversToLoad = works.compactMap { work in
                guard let cover = work.coverUrl, !cover.isEmpty else { return nil }
                let sourceId = work.coverSourceId ?? work.refs.first?.sourceId ?? "?"
                let referer = work.coverSourceId.flatMap { SourceRouter.shared.getSource(id: $0)?.imageReferer }
                return PinnedCover(workId: work.id, sourceId: sourceId, coverUrl: cover, referer: referer)
            }
        }

        let coverResults = await withTaskGroup(of: (cacheHit: Bool, succeeded: Bool).self) { group in
            for item in coversToLoad {
                group.addTask {
                    let wasCached = ImageCache.shared.image(for: item.coverUrl) != nil
                    let loaded = await ImageCache.shared.load(urlString: item.coverUrl, referer: item.referer)
                    return (wasCached, loaded != nil)
                }
            }
            var cacheHits = 0
            var succeeded = 0
            var failed = 0
            for await result in group {
                if result.cacheHit { cacheHits += 1 }
                if result.succeeded { succeeded += 1 } else { failed += 1 }
            }
            return (cacheHits, succeeded, failed)
        }

        let workload = NBRPhaseWorkload(
            worksTarget: target,
            worksCount: works.count,
            workIds: works.map(\.id),
            worksBySource: Self.countByPrimarySource(works),
            coversRequested: coversToLoad.count,
            coversCacheHits: coverResults.0,
            coversSucceeded: coverResults.1,
            coversFailed: coverResults.2
        )
        return BrowseOutcome(works: works, loadedCovers: coversToLoad, workload: workload)
    }

    private struct ReadOutcome {
        let chapter: SourceChapterItem?
        let workload: NBRPhaseWorkload
    }

    /// Abre o primeiro capítulo do idioma preferido (ou o capítulo fixado) e lê `pages` páginas com pré-carga.
    private func read(
        _ state: WorkLoadState?,
        fixedChapter: SourceChapterItem?,
        pages count: Int,
        preload: Int,
        dataSaver: Bool
    ) async -> ReadOutcome {
        let resolvedChapter: SourceChapterItem?
        if let fixedChapter {
            resolvedChapter = fixedChapter
        } else if let state {
            let byLanguage = state.chaptersByLanguage
            let chapters = byLanguage.first { LanguageCode.base($0.key) == "pt" }?.value ?? state.chapters
            resolvedChapter = chapters.min(by: { $0.chapterNumber < $1.chapterNumber }) ?? chapters.first
        } else {
            resolvedChapter = nil
        }

        guard let chapter = resolvedChapter else {
            return ReadOutcome(chapter: nil, workload: NBRPhaseWorkload())
        }
        guard let pages = try? await ChapterPageProvider.pages(for: chapter, mangaId: "nbr-benchmark", dataSaver: dataSaver) else {
            return ReadOutcome(
                chapter: chapter,
                workload: NBRPhaseWorkload(
                    chapterId: chapter.id,
                    chapterTitle: chapter.name,
                    chapterSourceId: chapter.sourceId,
                    chapterNumber: chapter.chapterNumber,
                    chapterLanguage: chapter.language
                )
            )
        }

        var pagesRequested = 0
        var pagesSucceeded = 0
        var pagesFailed = 0
        var prefetchesRequested = 0
        var prefetchesSucceeded = 0

        for index in pages.indices.prefix(count) {
            let page = pages[index]
            pagesRequested += 1
            if await ImageCache.shared.loadForDisplay(
                urlString: page.imageUrl,
                referer: page.referer,
                maxPixelWidth: 1290,
                cropBorders: false
            ) != nil {
                pagesSucceeded += 1
            } else {
                pagesFailed += 1
            }
            for ahead in pages.dropFirst(index + 1).prefix(preload) {
                prefetchesRequested += 1
                await ImageCache.shared.prefetch(urlString: ahead.imageUrl, referer: ahead.referer)
                if ImageDiskStore.shared.data(for: ahead.imageUrl) != nil {
                    prefetchesSucceeded += 1
                }
            }
        }

        let workload = NBRPhaseWorkload(
            chapterId: chapter.id,
            chapterTitle: chapter.name,
            chapterSourceId: chapter.sourceId,
            chapterNumber: chapter.chapterNumber,
            chapterLanguage: chapter.language,
            chapterTotalPages: pages.count,
            pagesRequested: pagesRequested,
            pagesSucceeded: pagesSucceeded,
            pagesFailed: pagesFailed,
            prefetchesRequested: prefetchesRequested,
            prefetchesSucceeded: prefetchesSucceeded
        )
        return ReadOutcome(chapter: chapter, workload: workload)
    }

    private func updateLibrary(
        _ works: [UnifiedWork],
        synced: [String: [String: Date]],
        addedAt: Date? = nil
    ) async -> (workload: NBRPhaseWorkload, synced: [String: [String: Date]]) {
        let filter = self.filter
        let round = LibraryChapterRefresh.Round()
        let stats = await withTaskGroup(of: (String, WorkLoadState).self) { group in
            for work in works {
                let known = synced[work.id] ?? [:]
                group.addTask {
                    let request = LibraryChapterRefresh.Request(
                        work: work, preferredLanguage: "pt-BR", latestKnownUploads: known,
                        deferListSince: addedAt
                    )
                    return (work.id, await LibraryChapterRefresh.load(request, filter: filter, round: round))
                }
            }
            var history = synced
            var loaded = 0
            var failed = 0
            var chapters = 0
            for await (id, state) in group {
                let chapterRefs = Set(state.chapters.map { "\($0.sourceId):\($0.mangaRemoteUrl)" })
                loaded += max(chapterRefs.count, state.loadedSourceCount)
                failed += state.failures.count + state.blockedRefs.count
                chapters += state.chapters.count
                for chapter in state.chapters {
                    guard let date = chapter.uploadDate else { continue }
                    let ref = "\(chapter.sourceId):\(chapter.mangaRemoteUrl)"
                    let previous = history[id]?[ref] ?? .distantPast
                    history[id, default: [:]][ref] = max(previous, date)
                }
                if let deferred = state.deferredList, let date = deferred.summary.newestUpload {
                    let previous = history[id]?[deferred.refId] ?? .distantPast
                    history[id, default: [:]][deferred.refId] = max(previous, date)
                }
            }
            return (loaded, failed, chapters, history)
        }
        let workload = NBRPhaseWorkload(
            worksTarget: works.count,
            worksCount: works.count,
            workIds: works.map(\.id),
            worksBySource: Self.countByPrimarySource(works),
            sourcesLoaded: stats.0,
            sourcesFailed: stats.1,
            chaptersFound: stats.2
        )
        return (workload, stats.3)
    }

    // MARK: - Helpers de contagem

    private static func countByPrimarySource(_ works: [UnifiedWork]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for work in works {
            let sourceId = work.refs.first?.sourceId ?? work.id.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "?"
            counts[sourceId, default: 0] += 1
        }
        return counts
    }

    private static func countAllRefsBySource(_ works: [UnifiedWork]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for work in works {
            for ref in work.refs {
                counts[ref.sourceId, default: 0] += 1
            }
        }
        return counts
    }
}
