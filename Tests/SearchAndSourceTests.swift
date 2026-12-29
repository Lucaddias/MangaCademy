import Foundation
import SwiftData
import Testing
@testable import MihonReader

@MainActor
struct SearchAndSourceTests {
    private func work(_ title: String, altTitles: [String] = []) -> UnifiedWork {
        let ref = WorkSourceRef(sourceId: title, sourceName: "Fonte", remoteUrl: "/\(title)", title: title, coverUrl: nil, languages: [])
        return UnifiedWork(ref: ref, altTitles: altTitles)
    }

    @Test func searchRanksDisplayedTitleBeforeAliasesAndUnrelatedResults() {
        let values = [
            work("Honeymoon"),
            work("Soldado a Monarca"),
            work("Outra obra", altTitles: ["Monarca"]),
            work("Monarca Mágico"),
            work("Monarca"),
            work("MONÁRCA Distante")
        ]
        let ranked = CatalogFeed.sortedSearchResults(values, query: "monarca")
        #expect(ranked.map(\.title) == ["Monarca", "Monarca Mágico", "MONÁRCA Distante", "Soldado a Monarca", "Outra obra", "Honeymoon"])
    }

    @Test func malformedMangaDexChapterResponseIsAnErrorRatherThanEmpty() throws {
        let (data, total) = try MangaDexSource.chapterFeedPage(["data": [[String: Any]](), "total": 0])
        #expect(data.isEmpty)
        #expect(total == 0)
        #expect(throws: HTTPError.self) { try MangaDexSource.chapterFeedPage(["errors": []]) }
        #expect(throws: HTTPError.self) { try MangaDexSource.chapterFeedPage(["data": "invalid", "total": 3]) }
    }
}

private actor SearchProbe {
    private(set) var searches: [String: Set<String>] = [:]
    private(set) var metadataStarted = 0
    private(set) var metadataCancelled = 0

    func searched(_ source: String, query: String) { searches[query, default: []].insert(source) }
    func started() { metadataStarted += 1 }
    func cancelled() { metadataCancelled += 1 }
    func count(_ query: String) -> Int { searches[query]?.count ?? 0 }
}

private final class SlowSearchSource: MangaSource, @unchecked Sendable {
    let id: String
    let name: String
    let language = "all"
    let baseUrl = ""
    let probe: SearchProbe
    let itemsPerPage: Int

    init(id: String, probe: SearchProbe, itemsPerPage: Int = 12) {
        self.id = id
        self.name = id
        self.probe = probe
        self.itemsPerPage = itemsPerPage
    }

    func fetchPopular(page: Int) async throws -> SourceMangaPage { .empty }
    func fetchLatest(page: Int) async throws -> SourceMangaPage { .empty }
    func search(query: String, page: Int) async throws -> SourceMangaPage {
        await probe.searched(id, query: query)
        guard page == 1 else { return .empty }
        return SourceMangaPage(items: (0..<itemsPerPage).map { index in
            SourceMangaItem(sourceId: id, remoteUrl: "\(query)-\(index)", title: "\(query) \(UUID().uuidString)", coverUrl: nil)
        }, hasNextPage: false)
    }
    func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        (try await fetchMetadata(remoteUrl: remoteUrl), [])
    }
    func fetchMetadata(remoteUrl: String) async throws -> SourceMangaDetail {
        await probe.started()
        // A consulta antiga fica em andamento até o teste trocar de termo e cancelar a tarefa.
        let delay: Duration = remoteUrl.hasPrefix("antigo-") ? .seconds(60) : .milliseconds(200)
        do { try await Task.sleep(for: delay) }
        catch { await probe.cancelled(); throw error }
        return SourceMangaDetail(remoteUrl: remoteUrl, title: remoteUrl)
    }
    func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] { [] }
}

@MainActor
struct SearchSchedulingTests {
    @Test func discoversAllSourcesWithBoundedEnrichmentBacklog() async throws {
        let probe = SearchProbe()
        let prefix = UUID().uuidString
        let sources = (0..<20).map { SlowSearchSource(id: "\(prefix)-\($0)", probe: probe) }
        let feed = CatalogFeed(testSources: sources)
        feed.reset(filter: .all, mode: .search("Monarca"))
        var peak = 0
        for _ in 0..<600 {
            peak = max(peak, feed.verifyingCount)
            if await probe.count("Monarca") == sources.count && !feed.isLoading && feed.works.count == sources.count * 12 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(await probe.count("Monarca") == sources.count)
        #expect(feed.works.count == sources.count * 12)
        // The high water mark plus at most eight in-flight pages, each with twelve items.
        #expect(peak <= 96 + 8 * 12)
    }

    @Test func rapidResetCancelsEnrichmentAndDoesNotPublishOldResults() async throws {
        let probe = SearchProbe()
        let prefix = UUID().uuidString
        let sources = (0..<4).map { SlowSearchSource(id: "\(prefix)-\($0)", probe: probe, itemsPerPage: 5) }
        let feed = CatalogFeed(testSources: sources)
        feed.reset(filter: .all, mode: .search("antigo"))
        for _ in 0..<100 {
            if await probe.metadataStarted > 0 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(await probe.metadataStarted > 0)
        feed.reset(filter: .all, mode: .search("novo"))
        for _ in 0..<400 {
            if await probe.count("novo") == sources.count && !feed.isLoading && !feed.works.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(await probe.metadataCancelled > 0)
        #expect(await probe.count("novo") == sources.count)
        #expect(!feed.works.isEmpty)
        #expect(feed.works.allSatisfy { $0.title.hasPrefix("novo") })
    }
}

private actor ReleaseGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if released { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}

private final class CachedResultSource: MangaSource, @unchecked Sendable {
    let item: SourceMangaItem
    let delay: UInt64
    let gate: ReleaseGate?
    var id: String { item.sourceId }
    var name: String { item.sourceId }
    let language = "all"
    let baseUrl = ""
    init(item: SourceMangaItem, delay: UInt64 = 0, gate: ReleaseGate? = nil) {
        self.item = item
        self.delay = delay
        self.gate = gate
    }
    func fetchPopular(page: Int) async throws -> SourceMangaPage { try await search(query: "", page: page) }
    func fetchLatest(page: Int) async throws -> SourceMangaPage { .empty }
    func search(query: String, page: Int) async throws -> SourceMangaPage {
        if let gate { await gate.wait() }
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        return SourceMangaPage(items: page == 1 ? [item] : [], hasNextPage: false)
    }
    func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        (SourceMangaDetail(remoteUrl: remoteUrl, title: item.title), [])
    }
    func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] { [] }
}

/// Fonte que conta quantas vezes a página da obra foi aberta pela verificação da busca.
private final class CountingDetailSource: MangaSource, @unchecked Sendable {
    let item: SourceMangaItem
    let delay: UInt64
    let gate: ReleaseGate?
    private let lock = NSLock()
    private var count = 0
    var detailCalls: Int { lock.withLock { count } }
    var id: String { item.sourceId }
    var name: String { item.sourceId }
    let language = "all"
    let baseUrl = ""
    init(item: SourceMangaItem, delay: UInt64 = 0, gate: ReleaseGate? = nil) {
        self.item = item
        self.delay = delay
        self.gate = gate
    }
    func fetchPopular(page: Int) async throws -> SourceMangaPage { .empty }
    func fetchLatest(page: Int) async throws -> SourceMangaPage { .empty }
    func search(query: String, page: Int) async throws -> SourceMangaPage {
        if let gate { await gate.wait() }
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        return SourceMangaPage(items: page == 1 ? [item] : [], hasNextPage: false)
    }
    func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        lock.withLock { count += 1 }
        return (SourceMangaDetail(remoteUrl: remoteUrl, title: item.title, genres: ["Action"]), [])
    }
    func fetchMetadata(remoteUrl: String) async throws -> SourceMangaDetail {
        try await fetchDetails(remoteUrl: remoteUrl).0
    }
    func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] { [] }
}

@MainActor
struct SearchMergeIntegrationTests {
    @Test func detailSearchProtectsTwoSavedIdentities() async throws {
        let container = try ModelContainer(for: ModelStore.schema, configurations: ModelConfiguration(schema: ModelStore.schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        let prefix = UUID().uuidString
        let sources = (0..<2).map { index in
            CachedResultSource(item: SourceMangaItem(sourceId: "\(prefix)-\(index)", remoteUrl: "/\(index)", title: "Obra", coverUrl: nil, hasFullMetadata: true))
        }
        for index in 0..<2 {
            context.insert(Manga(sourceId: "\(prefix)-\(index)", remoteUrl: "/\(index)", title: "Obra", isFavorite: true))
        }
        try context.save()
        let feed = CatalogFeed(testSources: sources)
        SearchResultsView.configureSafety(feed, context: context)
        feed.reset(filter: .all, mode: .search("Obra"))
        for _ in 0..<200 {
            if feed.works.count == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(feed.works.count == 2)
    }

    @Test(arguments: [true, false])
    func laterResultReconcilesAliasesUsingCachedMetadata(listingIsComplete: Bool) async throws {
        let prefix = UUID().uuidString
        let cover = "https://example.invalid/cover.png"
        let titles = ["Reader", "O leitor", "Reader"]
        let items = titles.enumerated().map { index, title in
            SourceMangaItem(sourceId: "\(prefix)-\(index)", remoteUrl: "/\(index)", title: title,
                            coverUrl: cover, altTitles: index == 2 && listingIsComplete ? ["O leitor"] : [],
                            hasFullMetadata: listingIsComplete)
        }
        for (index, item) in items.enumerated() {
            MetadataCache.shared.store(refId: item.id, altTitles: index == 2 ? ["O leitor"] : [], genres: [], coverUrl: cover, coverHash: 0x123456789abcdef0)
        }
        let gate1 = ReleaseGate()
        let gate2 = ReleaseGate()
        let sources: [MangaSource] = [
            CachedResultSource(item: items[0]),
            CachedResultSource(item: items[1], gate: gate1),
            CachedResultSource(item: items[2], gate: gate2),
        ]
        let feed = CatalogFeed(testSources: sources)
        feed.canMergeIdentities = { _ in .allow(preferredID: nil) }
        feed.reset(filter: .all, mode: .search("Reader"))
        for _ in 0..<200 {
            if feed.works.count == 1 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(feed.works.count == 1)
        await gate1.release()
        for _ in 0..<200 {
            if feed.works.count == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(feed.works.count == 2)
        let originalId = feed.works.first?.id
        await gate2.release()
        for _ in 0..<250 {
            if feed.works.count == 1 && feed.works.first?.refs.count == 3 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(feed.works.count == 1)
        #expect(feed.works.first?.refs.count == 3)
        #expect(feed.works.first?.id == originalId)
    }

    /// Print do usuário: "Overgeared" de várias fontes com a guarda recusando o primeiro grupo.
    @Test func searchShowsAtMostTwoCardsWhenGuardDeniesFirstGroup() async throws {
        let prefix = UUID().uuidString
        let languages = ["pt-BR", "en", "en", "id", "ar", "ar", "ar", "ar"]
        let items = languages.enumerated().map { index, language in
            SourceMangaItem(sourceId: "\(prefix)-\(index)", remoteUrl: "/og", title: "Overgeared", coverUrl: nil,
                            languages: [language], hasFullMetadata: true)
        }
        let protected = items[0].id
        let feed = CatalogFeed(testSources: items.map { CachedResultSource(item: $0) })
        feed.canMergeIdentities = { identities in
            identities.contains(protected) && identities.count > 1 ? .deny : .allow(preferredID: nil)
        }
        feed.reset(filter: .all, mode: .search("Overgeared"))
        for _ in 0..<300 {
            if feed.isExhausted && !feed.isLoading && feed.works.map(\.refs.count).reduce(0, +) == items.count { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(feed.works.count == 2)
        #expect(feed.works.map(\.refs.count).reduce(0, +) == items.count)
    }

    /// Item que o grafo liga a uma obra já verificada entra sem abrir a página da obra.
    @Test func graphSiblingSkipsDetailFetchInSearch() async throws {
        let prefix = UUID().uuidString
        let english = SourceMangaItem(sourceId: "\(prefix)-en", remoteUrl: "/og", title: "Overgeared", coverUrl: nil, languages: ["en"])
        let arabic = SourceMangaItem(sourceId: "\(prefix)-ar", remoteUrl: "/og-ar", title: "Overgeared AR", coverUrl: nil, languages: ["ar"])
        let gate = ReleaseGate()
        let first = CountingDetailSource(item: english)
        let second = CountingDetailSource(item: arabic, gate: gate)
        let feed = CatalogFeed(testSources: [first, second])
        feed.canMergeIdentities = { _ in .allow(preferredID: nil) }
        let graph = [english.id: "gw:7", arabic.id: "gw:7"]
        feed.graphKey = { graph[$0] }
        feed.reset(filter: .all, mode: .search("Overgeared"))
        for _ in 0..<300 {
            if feed.works.count == 1 && first.detailCalls == 1 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        await gate.release()
        for _ in 0..<300 {
            if feed.isExhausted && !feed.isLoading && feed.works.first?.refs.count == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(feed.works.count == 1)
        #expect(first.detailCalls == 1)
        #expect(second.detailCalls == 0)
        #expect(feed.graphShortcuts == 1)
    }

    @Test func searchMergesDifferentTitlesThroughGraphKey() async throws {
        let prefix = UUID().uuidString
        let english = SourceMangaItem(sourceId: "\(prefix)-en", remoteUrl: "/og", title: "Overgeared", coverUrl: nil,
                                      languages: ["en"], hasFullMetadata: true)
        let portuguese = SourceMangaItem(sourceId: "\(prefix)-pt", remoteUrl: "/greed", title: "As Aventuras de Greed", coverUrl: nil,
                                         languages: ["pt-BR"], hasFullMetadata: true)
        let feed = CatalogFeed(testSources: [CachedResultSource(item: english), CachedResultSource(item: portuguese)])
        feed.canMergeIdentities = { _ in .allow(preferredID: nil) }
        let graph = [english.id: "gw:42", portuguese.id: "gw:42"]
        feed.graphKey = { graph[$0] }
        feed.reset(filter: .all, mode: .search("Overgeared"))
        for _ in 0..<300 {
            if feed.isExhausted && !feed.isLoading && feed.works.first?.refs.count == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(feed.works.count == 1)
        #expect(Set(feed.works.first?.languages ?? []) == ["en", "pt-BR"])
    }

    @Test func catalogFeedFiltersOutAdultWorksUnconditionally() async throws {
        let prefix = UUID().uuidString
        let safeItem = SourceMangaItem(sourceId: "\(prefix)-0", remoteUrl: "/safe", title: "Obra Segura", coverUrl: nil, genres: ["Action"], hasFullMetadata: true)
        let adultItem = SourceMangaItem(sourceId: "\(prefix)-1", remoteUrl: "/adult", title: "Obra +18", coverUrl: nil, genres: ["Adult", "Smut"], hasFullMetadata: true)
        let feed = CatalogFeed(testSources: [CachedResultSource(item: safeItem), CachedResultSource(item: adultItem)])
        feed.reset(filter: .all, mode: .search("Obra"))
        for _ in 0..<200 {
            if feed.isExhausted && !feed.works.isEmpty && feed.blockedCount > 0 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(feed.works.map(\.title) == ["Obra Segura"])
        #expect(feed.blockedCount == 1)
    }
}
