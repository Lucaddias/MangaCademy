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
/// Imprime uma linha `NBR_RESULT {json}` e, se `NBR_OUTPUT` apontar para um arquivo, grava o JSON nele.
@MainActor
@Suite(.serialized)
struct NBRLiveBenchmark {
    nonisolated static var isLive: Bool { ProcessInfo.processInfo.environment["NBR_LIVE"] == "1" }

    struct Phase: Codable {
        let name: String
        let total: Int64
        let requests: Int
        let cacheHits: Int
        let byCategory: [String: NetworkUsageTotals]
        let topHosts: [String: Int64]
    }

    struct Report: Codable {
        var phases: [Phase] = []
        var total: Int64 { phases.reduce(0) { $0 + $1.total } }
    }

    private let meter = NetworkUsageMeter.shared
    private let filter = LanguageFilter.portuguese
    private let searchQuery = ProcessInfo.processInfo.environment["NBR_QUERY"] ?? "solo leveling"

    @Test(.enabled(if: NBRLiveBenchmark.isLive), .timeLimit(.minutes(15)))
    func liveScenario() async throws {
        // Começa do zero, como um app recém-instalado.
        URLCache.shared.removeAllCachedResponses()
        ImageCache.shared.clearCache()
        MetadataCache.shared.clear()
        meter.reset()

        var report = Report()
        let feed = CatalogFeed()
        var explored: [UnifiedWork] = []
        var found: [UnifiedWork] = []

        report.phases.append(await measure("1-explorar") {
            explored = await browse(feed, mode: .popular, target: 60)
        })
        report.phases.append(await measure("2-buscar") {
            found = await browse(feed, mode: .search(searchQuery), target: 20)
        })

        var loaded: WorkLoadState?
        report.phases.append(await measure("3-abrir-obra") {
            guard let work = found.first ?? explored.first else { return }
            let loader = WorkLoader(work: work, filter: filter)
            await loader.load()
            loaded = loader.state
        })

        report.phases.append(await measure("4-ler-capitulo") {
            guard let state = loaded else { return }
            await read(state, pages: 12, preload: 4)
        })

        let library = Array(explored.prefix(6))
        var synced: [String: [String: Date]] = [:]
        report.phases.append(await measure("5-atualizar-biblioteca") {
            synced = await updateLibrary(library, synced: [:])
        })
        report.phases.append(await measure("6-reabrir-explorar") {
            _ = await browse(feed, mode: .popular, target: 60)
        })
        report.phases.append(await measure("7-atualizar-biblioteca-de-novo") {
            _ = await updateLibrary(library, synced: synced)
        })

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(ReportOutput(report: report))
        print("NBR_RESULT \(String(decoding: json, as: UTF8.self))")
        for phase in report.phases {
            print("NBR_PHASE \(phase.name) \(ByteCountFormatter.string(fromByteCount: phase.total, countStyle: .binary)) req=\(phase.requests) cache=\(phase.cacheHits)")
        }
        print("NBR_TOTAL \(report.total) (\(ByteCountFormatter.string(fromByteCount: report.total, countStyle: .binary)))")
        if let path = ProcessInfo.processInfo.environment["NBR_OUTPUT"] {
            try json.write(to: URL(fileURLWithPath: path))
        }
        #expect(report.total > 0)
    }

    private struct ReportOutput: Codable {
        let total: Int64
        let phases: [Phase]
        init(report: Report) {
            total = report.total
            phases = report.phases
        }
    }

    // MARK: - Fases

    private func measure(_ name: String, _ body: () async -> Void) async -> Phase {
        meter.reset()
        await body()
        // As métricas de cada tarefa chegam um pouco depois da resposta.
        try? await Task.sleep(for: .seconds(2))
        let byCategory = meter.snapshot()
        let sum = byCategory.values.reduce(NetworkUsageTotals(), +)
        let hosts = meter.hostSnapshot().sorted { $0.value.total > $1.value.total }.prefix(8)
        return Phase(
            name: name,
            total: sum.total,
            requests: sum.requests,
            cacheHits: sum.cacheHits,
            byCategory: Dictionary(uniqueKeysWithValues: byCategory.map { ($0.key.rawValue, $0.value) }),
            topHosts: Dictionary(uniqueKeysWithValues: hosts.map { ($0.key, $0.value.total) })
        )
    }

    /// Carrega o catálogo até `target` obras (ou 60 s) e as capas delas, como a grade faria.
    private func browse(_ feed: CatalogFeed, mode: CatalogFeed.Mode, target: Int) async -> [UnifiedWork] {
        feed.reset(filter: filter, mode: mode)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(60)
        while clock.now < deadline, feed.works.count < target, !feed.isExhausted {
            try? await Task.sleep(for: .milliseconds(250))
        }
        let works = Array(feed.works.prefix(target))
        // Para as consultas que ainda estão em andamento (fonte inexistente = fila vazia).
        feed.reset(filter: filter, mode: mode, sourceId: "nbr.stop")
        await withTaskGroup(of: Void.self) { group in
            for work in works {
                guard let cover = work.coverUrl else { continue }
                let referer = work.coverSourceId.flatMap { SourceRouter.shared.getSource(id: $0)?.imageReferer }
                group.addTask { _ = await ImageCache.shared.load(urlString: cover, referer: referer) }
            }
        }
        return works
    }

    /// Abre o primeiro capítulo do idioma preferido e lê `pages` páginas com pré-carregamento.
    private func read(_ state: WorkLoadState, pages count: Int, preload: Int) async {
        let byLanguage = state.chaptersByLanguage
        let chapters = byLanguage.first { LanguageCode.base($0.key) == "pt" }?.value ?? state.chapters
        guard let chapter = chapters.min(by: { $0.chapterNumber < $1.chapterNumber }) ?? chapters.first,
              let pages = try? await ChapterPageProvider.pages(
                for: chapter,
                mangaId: "nbr-benchmark",
                // NBR_DATA_SAVER=1 mede o mesmo cenário com a Economia de dados ligada.
                dataSaver: ProcessInfo.processInfo.environment["NBR_DATA_SAVER"] == "1"
              ) else { return }
        for index in pages.indices.prefix(count) {
            let page = pages[index]
            _ = await ImageCache.shared.loadForDisplay(urlString: page.imageUrl, referer: page.referer, maxPixelWidth: 1290, cropBorders: false)
            for ahead in pages.dropFirst(index + 1).prefix(preload) {
                await ImageCache.shared.prefetch(urlString: ahead.imageUrl, referer: ahead.referer)
            }
        }
    }

    /// Mesmo carregamento do `LibraryUpdater.fetch` (`LibraryChapterRefresh`), com o idioma preferido.
    /// `synced` = o que cada obra já tem salvo (id → referência → envio mais novo), como na segunda rodada
    /// do app depois de gravar a primeira. Devolve o mesmo mapa depois desta rodada.
    private func updateLibrary(_ works: [UnifiedWork], synced: [String: [String: Date]]) async -> [String: [String: Date]] {
        let filter = self.filter
        let round = LibraryChapterRefresh.Round()
        return await withTaskGroup(of: (String, [String: Date]?).self) { group in
            for work in works {
                let known = synced[work.id]
                group.addTask {
                    let request = LibraryChapterRefresh.Request(
                        work: work,
                        preferredLanguage: "pt-BR",
                        latestKnownUploads: known ?? [:]
                    )
                    let state = await LibraryChapterRefresh.load(request, filter: filter, round: round)
                    guard !state.chapters.isEmpty else { return (work.id, nil) }
                    var latest = known ?? [:]
                    for chapter in state.chapters {
                        guard let date = chapter.uploadDate else { continue }
                        let ref = "\(chapter.sourceId):\(chapter.mangaRemoteUrl)"
                        latest[ref] = max(latest[ref] ?? .distantPast, date)
                    }
                    return (work.id, latest)
                }
            }
            var result: [String: [String: Date]] = [:]
            for await (id, latest) in group { if let latest { result[id] = latest } }
            return result
        }
    }
}
