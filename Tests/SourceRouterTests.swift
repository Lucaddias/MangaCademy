import Foundation
import Testing
@testable import MihonReader

private final class StubRouterSource: MangaSource, @unchecked Sendable {
    let id: String
    let name: String
    let language: String
    let baseUrl: String
    var imageReferer: String?

    var onPopular: ((Int, String) async throws -> SourceMangaPage)?
    var onLatest: ((Int, String) async throws -> SourceMangaPage)?
    var onSearch: ((String, Int, String) async throws -> SourceMangaPage)?
    var onDetails: ((String, String) async throws -> (SourceMangaDetail, [SourceChapterItem]))?
    var onMetadata: ((String, String) async throws -> SourceMangaDetail)?
    var onPages: ((String, String, String) async throws -> [SourcePageItem])?

    init(id: String, name: String, language: String = "en", baseUrl: String) {
        self.id = id
        self.name = name
        self.language = language
        self.baseUrl = baseUrl
        self.imageReferer = "\(baseUrl)/"
    }

    func fetchPopular(page: Int) async throws -> SourceMangaPage {
        if let onPopular { return try await onPopular(page, baseUrl) }
        return .empty
    }

    func fetchLatest(page: Int) async throws -> SourceMangaPage {
        if let onLatest { return try await onLatest(page, baseUrl) }
        return .empty
    }

    func search(query: String, page: Int) async throws -> SourceMangaPage {
        if let onSearch { return try await onSearch(query, page, baseUrl) }
        return .empty
    }

    func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        if let onDetails { return try await onDetails(remoteUrl, baseUrl) }
        return (SourceMangaDetail(remoteUrl: remoteUrl, title: name), [])
    }

    func fetchMetadata(remoteUrl: String) async throws -> SourceMangaDetail {
        if let onMetadata { return try await onMetadata(remoteUrl, baseUrl) }
        return try await fetchDetails(remoteUrl: remoteUrl).0
    }

    func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] {
        if let onPages { return try await onPages(chapterRemoteUrl, mangaRemoteUrl, baseUrl) }
        return []
    }
}

private actor AttemptCounter {
    var count = 0
    var active = 0
    var maxActive = 0
    var seenBaseUrls: [String] = []

    func increment(baseUrl: String = "") -> Int {
        count += 1
        if !baseUrl.isEmpty { seenBaseUrls.append(baseUrl) }
        return count
    }

    func enter() {
        active += 1
        maxActive = max(maxActive, active)
    }

    func leave() {
        active = max(0, active - 1)
    }
}

private final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { self.current = start }

    var now: Date { lock.withLock { current } }

    func advance(by interval: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(interval) }
    }
}

struct SourceRouterTests {
    private func isolatedDefaults() -> UserDefaults {
        UserDefaults(suiteName: "router-\(UUID().uuidString)")!
    }

    private func definition(
        id: String,
        name: String? = nil,
        lang: String = "en",
        baseUrl: String = "https://primary.example",
        tier: SourceTier = .theme,
        contentWarning: String = "SAFE",
        mirrors: [String]? = nil
    ) -> SourceDefinition {
        SourceDefinition(
            id: id,
            name: name ?? id,
            lang: lang,
            baseUrl: baseUrl,
            tier: tier,
            contentWarning: contentWarning,
            engine: SourceEngineConfig(type: "madara"),
            mirrors: mirrors
        )
    }

    @Test func customizableSourceJoinsCatalogOnlyWithConfiguredAddress() {
        let id = "ky-6351052922295965587"
        let router = SourceRouter(defaults: isolatedDefaults())

        #expect(router.definition(for: id)?.requiresBaseUrlOverride == true)
        #expect(router.getSource(id: id) != nil)
        #expect(!router.catalogSources(for: .all).contains { $0.id == id })

        #expect(router.setBaseUrlOverride("https://example.invalid", for: id, confirmedHost: "example.invalid"))
        #expect(router.catalogSources(for: .all).first { $0.id == id }?.baseUrl == "https://example.invalid")

        #expect(router.setBaseUrlOverride(nil, for: id))
        #expect(!router.catalogSources(for: .all).contains { $0.id == id })
    }

    @Test func bundledCatalogLoadsAllSourcesAndResolvesLegacyIds() {
        let router = SourceRouter(defaults: isolatedDefaults())
        #if NEXUS_INTEGRATION
        #expect(router.totalSourceCount == 434)
        #else
        #expect(router.totalSourceCount == 433)
        #endif
        #expect(!router.definitions.contains { $0.isNsfw || $0.contentWarning == "NSFW" })
        #expect(router.definitions.contains { $0.contentWarning == "MIXED" })
        for adultId in ["comick", "ky-5815628626283130746", "ky-7576857265985588198", "ky-4647982373411241498", "ky-8123244641427878412"] {
            #expect(router.getSource(id: adultId) == nil)
        }
        #expect(!SourceCatalogLoader.builtInNativeDefinitions.contains { $0.id == "comick" })
        #expect(router.resolveLegacySourceId("4972933717624256217", name: "ComicK") == nil)

        #if NEXUS_INTEGRATION
        let nativeIds = ["nexustoons", "asurascans", "mangadex", "weebcentral"]
        #else
        let nativeIds = ["asurascans", "mangadex", "weebcentral"]
        #expect(router.getSource(id: "nexustoons") == nil)
        #endif
        for nativeId in nativeIds {
            #expect(router.getSource(id: nativeId) != nil, "\(nativeId) deve estar registrada")
            #expect(router.definition(for: nativeId)?.tier == .native)
        }
        // IDs já salvos na biblioteca dos usuários (`ky-<id>`) permanecem válidos
        #expect(router.getSource(id: "ky-5257426184455231951") != nil)

        let englishSources = router.catalogSources(for: .english)
        #expect(englishSources.first?.id == "mangadex")
        let asuraIdx = englishSources.firstIndex { $0.id == "asurascans" }
        let weebIdx = englishSources.firstIndex { $0.id == "weebcentral" }
        let firstThemeIdx = englishSources.firstIndex { router.definition(for: $0.id)?.tier == .theme }
        #expect(asuraIdx != nil && weebIdx != nil && firstThemeIdx != nil)
        #expect(asuraIdx! < firstThemeIdx!)
        #expect(weebIdx! < firstThemeIdx!)

        #expect(router.resolveLegacySourceId("6247824327199706550", name: "Asura Scans") == "asurascans")
        #expect(router.resolveLegacySourceId("5304928452449566995", name: "Nexus Toons") == "nexustoons")
        #expect(router.resolveLegacySourceId("2131019126180322627", name: "Weeb Central") == "weebcentral")
    }

    @Test func retriesTransientErrorsAndSkipsRetriesOnBlockedOrClientError() async throws {
        let counter = AttemptCounter()
        let blockedCounter = AttemptCounter()
        let notFoundCounter = AttemptCounter()

        let policy = SourceRouterPolicy(
            listMaxRetries: 1,
            detailMaxRetries: 2,
            retryDelays: [.milliseconds(5), .milliseconds(5)]
        )
        let defs = [
            definition(id: "flaky", tier: .native),
            definition(id: "cf", tier: .native),
            definition(id: "missing", tier: .native),
        ]
        let router = SourceRouter(definitions: defs, defaults: isolatedDefaults(), policy: policy, rawSourceFactory: { def, baseUrl in
            let stub = StubRouterSource(id: def.id, name: def.name, baseUrl: baseUrl)
            switch def.id {
            case "flaky":
                stub.onDetails = { remoteUrl, _ in
                    let attempt = await counter.increment()
                    if attempt < 3 { throw HTTPError.badStatus(503) }
                    return (SourceMangaDetail(remoteUrl: remoteUrl, title: "OK"), [])
                }
            case "cf":
                stub.onPopular = { _, _ in
                    _ = await blockedCounter.increment()
                    throw HTTPError.blocked
                }
            case "missing":
                stub.onDetails = { _, _ in
                    _ = await notFoundCounter.increment()
                    throw HTTPError.badStatus(404)
                }
            default:
                break
            }
            return stub
        })

        let (detail, _) = try await router.fetchDetails(sourceId: "flaky", remoteUrl: "/obra")
        #expect(detail.title == "OK")
        #expect(await counter.count == 3)
        #expect(router.status(for: "flaky") == .healthy)
        #expect(router.health(for: "flaky").totalSuccesses == 1)
        #expect(router.health(for: "flaky").consecutiveFailures == 0)

        await #expect(throws: HTTPError.blocked) {
            _ = try await router.fetchPopular(sourceId: "cf", page: 1)
        }
        #expect(await blockedCounter.count == 1)
        if case .blocked = router.status(for: "cf") {
        } else {
            Issue.record("Fonte bloqueada deveria entrar em .blocked")
        }

        await #expect(throws: HTTPError.badStatus(404)) {
            _ = try await router.fetchDetails(sourceId: "missing", remoteUrl: "/404")
        }
        #expect(await notFoundCounter.count == 1)
    }

    @Test func circuitBreakerOpensPrioritizesHealthyAndRecovers() async throws {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_000_000))
        let counter = AttemptCounter()
        var shouldFail = true

        let policy = SourceRouterPolicy(
            listMaxRetries: 0,
            detailMaxRetries: 0,
            retryDelays: [],
            failureCooldowns: [30, 120]
        )
        let defs = [
            definition(id: "alpha", name: "Alpha", tier: .theme),
            definition(id: "beta", name: "Beta", tier: .theme),
        ]
        let router = SourceRouter(
            definitions: defs,
            defaults: isolatedDefaults(),
            policy: policy,
            now: { clock.now }
        ) { def, baseUrl in
            let stub = StubRouterSource(id: def.id, name: def.name, baseUrl: baseUrl)
            if def.id == "alpha" {
                stub.onDetails = { remoteUrl, _ in
                    _ = await counter.increment()
                    if shouldFail { throw HTTPError.badStatus(500) }
                    return (SourceMangaDetail(remoteUrl: remoteUrl, title: "Alpha"), [])
                }
            } else {
                stub.onPopular = { _, _ in
                    SourceMangaPage(items: [SourceMangaItem(sourceId: "beta", remoteUrl: "/b", title: "Beta", coverUrl: nil)], hasNextPage: false)
                }
            }
            return stub
        }

        // Torna Beta saudável primeiro
        _ = try await router.fetchPopular(sourceId: "beta", page: 1)

        // 1ª falha -> degraded(1)
        await #expect(throws: HTTPError.badStatus(500)) {
            _ = try await router.fetchDetails(sourceId: "alpha", remoteUrl: "/1")
        }
        #expect(router.status(for: "alpha") == .degraded(failures: 1))

        // 2ª falha -> circuitOpen
        await #expect(throws: HTTPError.badStatus(500)) {
            _ = try await router.fetchDetails(sourceId: "alpha", remoteUrl: "/2")
        }
        if case .circuitOpen = router.status(for: "alpha") {
        } else {
            Issue.record("Após 2 falhas consecutivas o circuito deveria abrir")
        }

        // Chamada durante cooldown não bate na fonte
        await #expect(throws: SourceRouterError.self) {
            _ = try await router.fetchDetails(sourceId: "alpha", remoteUrl: "/3")
        }
        #expect(await counter.count == 2)

        // Fontes saudáveis vêm antes de fontes com circuito aberto
        let ordered = router.catalogSources(for: .english)
        #expect(ordered.map { $0.id } == ["beta", "alpha"])

        // Cancelamento não conta como falha
        let cancelRouter = SourceRouter(definitions: [definition(id: "c", tier: .native)], defaults: isolatedDefaults(), policy: policy, rawSourceFactory: { def, baseUrl in
            let stub = StubRouterSource(id: def.id, name: def.name, baseUrl: baseUrl)
            stub.onDetails = { _, _ in throw CancellationError() }
            return stub
        })
        await #expect(throws: CancellationError.self) {
            _ = try await cancelRouter.fetchDetails(sourceId: "c", remoteUrl: "/x")
        }
        #expect(cancelRouter.health(for: "c").totalFailures == 0)
        #expect(cancelRouter.status(for: "c") == .unknown)

        // Após o cooldown expirar, sucesso restaura .healthy
        clock.advance(by: 35)
        shouldFail = false
        let (recovered, _) = try await router.fetchDetails(sourceId: "alpha", remoteUrl: "/4")
        #expect(recovered.title == "Alpha")
        #expect(router.status(for: "alpha") == .healthy)
        #expect(router.health(for: "alpha").consecutiveFailures == 0)
    }

    @Test func coalescesConcurrentCallsAndKeepsSurvivingWaiterOnCancel() async throws {
        let counter = AttemptCounter()
        let started = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let release = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let policy = SourceRouterPolicy(listMaxRetries: 0, detailMaxRetries: 0, retryDelays: [])
        let router = SourceRouter(definitions: [definition(id: "s", tier: .native)], defaults: isolatedDefaults(), policy: policy, rawSourceFactory: { def, baseUrl in
            let stub = StubRouterSource(id: def.id, name: def.name, baseUrl: baseUrl)
            stub.onDetails = { remoteUrl, _ in
                _ = await counter.increment()
                started.continuation.yield(())
                var completion = release.stream.makeAsyncIterator()
                _ = await completion.next()
                try Task.checkCancellation()
                return (SourceMangaDetail(remoteUrl: remoteUrl, title: "Shared"), [])
            }
            return stub
        })

        let survivingTask = Task { try await router.fetchDetails(sourceId: "s", remoteUrl: "/work") }
        var requests = started.stream.makeAsyncIterator()
        _ = await requests.next()

        let cancelledTask = Task { try await router.fetchDetails(sourceId: "s", remoteUrl: "/work") }
        try await Task.sleep(for: .milliseconds(25))
        cancelledTask.cancel()

        await #expect(throws: CancellationError.self) { _ = try await cancelledTask.value }
        release.continuation.finish()
        let (detail, _) = try await survivingTask.value
        #expect(detail.title == "Shared")
        #expect(await counter.count == 1)
    }

    @Test func enforcesPerSourceConcurrencyLimitForThemeSources() async throws {
        let tracker = AttemptCounter()
        let policy = SourceRouterPolicy(listMaxRetries: 0, detailMaxRetries: 0, retryDelays: [], themeConcurrency: 2)
        let router = SourceRouter(definitions: [definition(id: "theme", tier: .theme)], defaults: isolatedDefaults(), policy: policy, rawSourceFactory: { def, baseUrl in
            let stub = StubRouterSource(id: def.id, name: def.name, baseUrl: baseUrl)
            stub.onDetails = { remoteUrl, _ in
                await tracker.enter()
                try await Task.sleep(for: .milliseconds(40))
                await tracker.leave()
                return (SourceMangaDetail(remoteUrl: remoteUrl, title: remoteUrl), [])
            }
            return stub
        })

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<8 {
                group.addTask {
                    _ = try await router.fetchDetails(sourceId: "theme", remoteUrl: "/obra-\(i)")
                }
            }
            try await group.waitForAll()
        }
        #expect(await tracker.maxActive <= 2)
    }

    @Test func normalizesDuplicateItemsChaptersAndPages() async throws {
        let router = SourceRouter(definitions: [definition(id: "norm", lang: "pt-br", baseUrl: "https://norm.example", tier: .native)], defaults: isolatedDefaults(), rawSourceFactory: { def, baseUrl in
            let stub = StubRouterSource(id: def.id, name: def.name, language: def.normalizedLanguage, baseUrl: baseUrl)
            stub.onPopular = { _, _ in
                SourceMangaPage(
                    items: [
                        SourceMangaItem(sourceId: "", remoteUrl: " /a ", title: "  Obra A ", coverUrl: " https://img/a.jpg ", genres: ["Ação", "ação"]),
                        SourceMangaItem(sourceId: "other", remoteUrl: "/a", title: "Obra A", coverUrl: nil),
                        SourceMangaItem(sourceId: "", remoteUrl: "/empty", title: "   ", coverUrl: nil),
                    ],
                    hasNextPage: true
                )
            }
            stub.onDetails = { remoteUrl, _ in
                let detail = SourceMangaDetail(remoteUrl: "", title: " Obra A ", genres: ["Drama", "drama"], altTitles: ["Alt", "Alt"])
                let chapters = [
                    SourceChapterItem(remoteUrl: "/c2", name: "Cap 2", chapterNumber: 2, orderIndex: 9),
                    SourceChapterItem(remoteUrl: "/c2", name: "Cap 2 dup", chapterNumber: 2, orderIndex: 8),
                    SourceChapterItem(remoteUrl: "/c1", name: "Cap 1", chapterNumber: 1, orderIndex: 7),
                ]
                return (detail, chapters)
            }
            stub.onPages = { _, _, _ in
                [
                    SourcePageItem(pageNumber: 99, imageUrl: "https://cdn/1.jpg", referer: nil),
                    SourcePageItem(pageNumber: 5, imageUrl: "https://cdn/1.jpg", referer: nil),
                    SourcePageItem(pageNumber: 2, imageUrl: "   ", referer: nil),
                    SourcePageItem(pageNumber: 10, imageUrl: "https://cdn/2.jpg", referer: "https://custom/"),
                ]
            }
            return stub
        })

        let page = try await router.fetchPopular(sourceId: "norm", page: 1)
        #expect(page.items.count == 1)
        #expect(page.items[0].sourceId == "norm")
        #expect(page.items[0].remoteUrl == "/a")
        #expect(page.items[0].title == "Obra A")
        #expect(page.items[0].languages == ["pt-BR"])
        #expect(page.items[0].genres == ["Ação"])

        let (detail, chapters) = try await router.fetchDetails(sourceId: "norm", remoteUrl: "/a")
        #expect(detail.remoteUrl == "/a")
        #expect(detail.genres == ["Drama"])
        #expect(detail.altTitles == ["Alt"])
        #expect(chapters.map(\.remoteUrl) == ["/c2", "/c1"])
        #expect(chapters.map(\.orderIndex) == [0, 1])
        #expect(chapters.allSatisfy { $0.sourceId == "norm" && $0.mangaRemoteUrl == "/a" && $0.language == "pt-BR" })

        let pages = try await router.fetchPages(sourceId: "norm", chapterRemoteUrl: "/c2", mangaRemoteUrl: "/a")
        #expect(pages.map(\.pageNumber) == [1, 2])
        #expect(pages.map(\.imageUrl) == ["https://cdn/1.jpg", "https://cdn/2.jpg"])
        #expect(pages[0].referer == "https://norm.example/")
        #expect(pages[1].referer == "https://custom/")
    }

    @Test func mirrorFailoverAndBaseUrlOverrideWorkAndPersist() async throws {
        let tracker = AttemptCounter()
        let defaults = isolatedDefaults()
        let policy = SourceRouterPolicy(listMaxRetries: 0, detailMaxRetries: 0, retryDelays: [])
        let defs = [
            definition(
                id: "mirrored",
                baseUrl: "https://primary.example",
                tier: .native,
                mirrors: ["https://mirror.example"]
            )
        ]

        let router = SourceRouter(definitions: defs, defaults: defaults, policy: policy, rawSourceFactory: { def, baseUrl in
            let stub = StubRouterSource(id: def.id, name: def.name, baseUrl: baseUrl)
            stub.onPopular = { _, url in
                _ = await tracker.increment(baseUrl: url)
                if url == "https://primary.example" {
                    throw URLError(.cannotConnectToHost)
                }
                return SourceMangaPage(items: [SourceMangaItem(sourceId: def.id, remoteUrl: "/ok", title: "Ok", coverUrl: nil)], hasNextPage: false)
            }
            return stub
        })

        let page = try await router.fetchPopular(sourceId: "mirrored", page: 1)
        #expect(page.items.first?.title == "Ok")
        #expect(await tracker.seenBaseUrls == ["https://primary.example", "https://mirror.example"])
        #expect(router.health(for: "mirrored").activeMirrorUrl == "https://mirror.example")
        #expect(router.activeBaseUrl(for: "mirrored") == "https://mirror.example")

        #expect(!router.setBaseUrlOverride("invalid-domain", for: "mirrored"))
        #expect(router.setBaseUrlOverride("https://custom.example/", for: "mirrored", confirmedHost: "custom.example"))
        #expect(router.activeBaseUrl(for: "mirrored") == "https://custom.example")
        #expect(router.getSource(id: "mirrored")?.baseUrl == "https://custom.example")

        let reloaded = SourceRouter(definitions: defs, defaults: defaults, policy: policy, rawSourceFactory: { def, baseUrl in
            StubRouterSource(id: def.id, name: def.name, baseUrl: baseUrl)
        })
        #expect(reloaded.activeBaseUrl(for: "mirrored") == "https://custom.example")
        #expect(reloaded.setBaseUrlOverride(nil, for: "mirrored"))
        #expect(reloaded.activeBaseUrl(for: "mirrored") == "https://primary.example")
    }

    @Test func routerExcludesNsfwSourcesTracksMixedAndFiltersAdultItems() async throws {
        let defs = [
            definition(id: "safe-src", name: "Safe Source", contentWarning: "SAFE"),
            definition(id: "mixed-src", name: "Mixed Source", contentWarning: "MIXED"),
            definition(id: "nsfw-src", name: "Adult Only", contentWarning: "NSFW"),
            definition(id: "adult-mixed", name: "Manhwa18TX", contentWarning: "MIXED"),
        ]
        let router = SourceRouter(definitions: defs, defaults: isolatedDefaults(), rawSourceFactory: { def, baseUrl in
            let stub = StubRouterSource(id: def.id, name: def.name, baseUrl: baseUrl)
            stub.onPopular = { _, _ in
                SourceMangaPage(
                    items: [
                        SourceMangaItem(sourceId: def.id, remoteUrl: "/ok", title: "Obra Segura", coverUrl: nil, genres: ["Fantasy"], isConfirmedNonAdult: true),
                        SourceMangaItem(sourceId: def.id, remoteUrl: "/nsfw", title: "Obra +18", coverUrl: nil, genres: ["Adult", "Smut"], isConfirmedNonAdult: true),
                        SourceMangaItem(sourceId: def.id, remoteUrl: "/unknown", title: "Sem classificação", coverUrl: nil, genres: ["Fantasy"], hasFullMetadata: true),
                    ],
                    hasNextPage: true
                )
            }
            return stub
        })

        #expect(router.getSource(id: "safe-src") != nil)
        #expect(router.getSource(id: "mixed-src") != nil)
        #expect(router.getSource(id: "nsfw-src") == nil)
        #expect(router.getSource(id: "adult-mixed") == nil)
        #expect(!router.isMixed("safe-src"))
        #expect(router.isMixed("mixed-src"))

        let page = try await router.fetchPopular(sourceId: "mixed-src", page: 1)
        #expect(page.items.map(\.title) == ["Obra Segura"])
        #expect(page.hasNextPage)
    }

    @MainActor
    @Test func sourceBrowseViewModelSkipsFilteredMixedPages() async throws {
        let sourceId = "mixed-\(UUID().uuidString)"
        let stub = StubRouterSource(id: sourceId, name: "Mixed Test", baseUrl: "https://mixed.example")
        stub.onPopular = { page, _ in
            if page == 1 {
                return SourceMangaPage(
                    items: [SourceMangaItem(sourceId: sourceId, remoteUrl: "/p1-adult", title: "Só Adulto", coverUrl: nil, hasFullMetadata: false)],
                    hasNextPage: true
                )
            }
            return SourceMangaPage(
                items: [
                    SourceMangaItem(sourceId: sourceId, remoteUrl: "/p2-adult", title: "Escondido", coverUrl: nil, hasFullMetadata: false),
                    SourceMangaItem(sourceId: sourceId, remoteUrl: "/p2-safe", title: "Seguro", coverUrl: nil, isConfirmedNonAdult: true),
                ],
                hasNextPage: false
            )
        }
        let router = SourceRouter(definitions: [definition(id: sourceId, name: "Mixed Test", contentWarning: "MIXED")],
                                  defaults: isolatedDefaults(), rawSourceFactory: { _, _ in stub })
        let vm = SourceBrowseViewModel(source: try #require(router.getSource(id: sourceId)))
        vm.loadMore()
        for _ in 0..<300 {
            if !vm.isLoading && !vm.hasNext { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(vm.works.map(\.title) == ["Seguro"])
    }

    @MainActor
    @Test func catalogRefreshCannotReuseCachedMetadataAsContentRating() async throws {
        let sourceId = UUID().uuidString
        let attempts = AttemptCounter()
        let stub = StubRouterSource(id: sourceId, name: "Mixed Test", baseUrl: "https://mixed.example")
        let original = SourceMangaItem(sourceId: sourceId, remoteUrl: "/original", title: "Primeira obra",
                                       coverUrl: nil, genres: ["Fantasy"], hasFullMetadata: true, isConfirmedNonAdult: true)
        let next = SourceMangaItem(sourceId: sourceId, remoteUrl: "/next", title: "Segunda obra",
                                   coverUrl: nil, hasFullMetadata: true, isConfirmedNonAdult: true)
        stub.onLatest = { page, _ in
            if page == 2 { return SourceMangaPage(items: [next], hasNextPage: false) }
            if await attempts.increment() == 1 {
                return SourceMangaPage(items: [original], hasNextPage: false)
            }
            var unclassified = original
            unclassified.isConfirmedNonAdult = false
            return SourceMangaPage(items: [unclassified], hasNextPage: true)
        }
        let router = SourceRouter(definitions: [definition(id: sourceId, name: "Mixed Test", contentWarning: "MIXED")],
                                  defaults: isolatedDefaults(), rawSourceFactory: { _, _ in stub })
        let feed = CatalogFeed(testSources: [try #require(router.getSource(id: sourceId))])
        var observedItems: [String] = []
        feed.onLatestPage = { observedItems.append(contentsOf: $0.map(\.id)) }

        feed.reset(filter: .all, mode: .latest)
        for _ in 0..<200 where feed.works.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(feed.works.map(\.title) == [original.title])
        #expect(MetadataCache.shared.entry(for: original.id) != nil)

        observedItems.removeAll()
        feed.retry()
        for _ in 0..<200 {
            if feed.isExhausted && !feed.works.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(feed.works.map(\.title) == [next.title])
        #expect(observedItems == [next.id])
    }
}
