import Foundation
import SwiftData
import Testing
@testable import MihonReader

// MARK: - Servidor falso

/// Fontes falsas em `nbr4-library.invalid`: página da obra (HTML grande) e endpoint de capítulos (JSON).
/// Conta requisições e bytes servidos por tipo.
private final class LibraryStub: URLProtocol, @unchecked Sendable {
    static let host = "nbr4-library.invalid"
    static let lock = NSLock()
    nonisolated(unsafe) static var requests: [String] = []
    nonisolated(unsafe) static var bytes = 0
    nonisolated(unsafe) static var failing = Set<String>()
    nonisolated(unsafe) static var chapterTotal = 300
    /// Data de envio do capítulo mais novo; os outros são um dia mais velhos cada.
    static let newest = Date(timeIntervalSince1970: 1_800_000_000)

    static let client = HTTPClient(protocolClasses: [LibraryStub.self])

    static func reset(failing: Set<String> = [], chapterTotal: Int = 300) {
        lock.withLock {
            requests = []
            bytes = 0
            self.failing = failing
            self.chapterTotal = chapterTotal
        }
    }

    static var snapshot: (requests: [String], bytes: Int) { lock.withLock { (requests, bytes) } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let parts = url.path.split(separator: "/").map(String.init) // [fonte, tipo, obra]
        let source = parts.first ?? ""
        let kind = parts.count > 1 ? parts[1] : ""
        let limit = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "limit" }?.value.flatMap(Int.init)
        let (failing, total) = Self.lock.withLock { (Self.failing, Self.chapterTotal) }
        var status = 200
        var body = Data()
        if failing.contains(source) {
            status = 500
        } else if kind == "detail" {
            // Página da obra: ~40 KB como um tema WordPress típico.
            body = Data(("<html><body><h1>Obra</h1>" + String(repeating: "<div class='x'>texto</div>", count: 1_500) + "</body></html>").utf8)
        } else {
            let count = min(limit ?? total, total)
            let list = (0..<count).map { i -> [String: Any] in
                let number = total - i
                return ["u": "/\(source)/c/\(number)", "n": "Capítulo \(number)", "num": number,
                        "d": Self.newest.addingTimeInterval(Double(-i) * 86_400).timeIntervalSince1970]
            }
            body = try! JSONSerialization.data(withJSONObject: list)
        }
        Self.lock.withLock {
            Self.requests.append("\(source)/\(kind)\(limit.map { "?limit=\($0)" } ?? "")")
            Self.bytes += body.count
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json", "Cache-Control": "no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Fonte de teste: `fetchDetails` baixa a página da obra e a lista inteira (como Madara/ComicK);
/// `fetchChapterList` usa só o endpoint de capítulos quando `chapterEndpoint` está ligado.
private final class StubSource: MangaSource, @unchecked Sendable {
    let id: String
    let name: String
    let language = "pt-BR"
    let baseUrl = "https://\(LibraryStub.host)"
    let chapterEndpoint: Bool
    var supportsRecentChapterList: Bool { chapterEndpoint }
    private let http = LibraryStub.client

    init(_ id: String, chapterEndpoint: Bool = true) {
        self.id = id
        self.name = id.uppercased()
        self.chapterEndpoint = chapterEndpoint
    }

    func fetchPopular(page: Int) async throws -> SourceMangaPage { .empty }
    func fetchLatest(page: Int) async throws -> SourceMangaPage { .empty }
    func search(query: String, page: Int) async throws -> SourceMangaPage { .empty }
    func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] { [] }

    func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        _ = try await http.data("\(baseUrl)/\(id)/detail\(remoteUrl)")
        return (SourceMangaDetail(remoteUrl: remoteUrl, title: "Obra"), try await chapters(remoteUrl, limit: nil))
    }

    func fetchChapterList(remoteUrl: String, languages: [String], limit: Int?) async throws -> [SourceChapterItem]? {
        guard chapterEndpoint else { return nil }
        return try await chapters(remoteUrl, limit: limit)
    }

    private func chapters(_ remoteUrl: String, limit: Int?) async throws -> [SourceChapterItem] {
        let query = limit.map { "?limit=\($0)" } ?? ""
        let (data, _) = try await http.data("\(baseUrl)/\(id)/chapters\(remoteUrl)\(query)")
        let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return list.enumerated().map { index, item in
            SourceChapterItem(
                remoteUrl: item["u"] as? String ?? "",
                name: item["n"] as? String ?? "",
                chapterNumber: Double(item["num"] as? Int ?? -1),
                orderIndex: index,
                uploadDate: (item["d"] as? Double).map(Date.init(timeIntervalSince1970:)),
                language: "pt-BR",
                sourceId: id,
                mangaRemoteUrl: remoteUrl
            )
        }
    }
}

// MARK: - Testes

@Suite(.serialized)
struct LibraryRefreshTests {
    private let sources: [String: StubSource] = [
        "nbr4a": StubSource("nbr4a"),
        "nbr4b": StubSource("nbr4b"),
        "nbr4c": StubSource("nbr4c"),
        "nbr4d": StubSource("nbr4d"),
        "nbr4html": StubSource("nbr4html", chapterEndpoint: false),
    ]

    private func uploads(_ date: Date) -> [String: Date] {
        Dictionary(uniqueKeysWithValues: sources.keys.map { (ref($0).id, date) })
    }

    private var lookup: LibraryChapterRefresh.SourceLookup {
        let sources = self.sources
        return { sources[$0] }
    }

    private func ref(_ source: String, _ path: String = "/obra") -> WorkSourceRef {
        WorkSourceRef(sourceId: source, sourceName: source.uppercased(), remoteUrl: path, title: "Obra", coverUrl: nil, languages: ["pt-BR"])
    }

    private func work(_ refs: [WorkSourceRef]) -> UnifiedWork {
        UnifiedWork(id: refs[0].id, title: "Obra", coverUrl: nil, refs: refs)!
    }

    private func signal(_ ref: WorkSourceRef, chapter: Int = 300) -> LibraryRecentUpdates.Signal {
        let item = SourceMangaItem(sourceId: ref.sourceId, remoteUrl: ref.remoteUrl, title: ref.title, coverUrl: nil,
                                  latestChapterName: "Capítulo \(chapter)")
        return LibraryRecentUpdates.Signal(item)!
    }

    /// Antes: até 4 fontes por obra, cada uma com página da obra + lista inteira.
    /// Agora: só a fonte preferida e só os capítulos mais recentes.
    @Test func preferredSourceOnlyAndRecentChaptersCutBytes() async throws {
        let refs = ["nbr4b", "nbr4a", "nbr4c", "nbr4d"].map { ref($0) }
        LibraryStub.reset()
        for ref in refs { _ = try await sources[ref.sourceId]!.fetchDetails(remoteUrl: ref.remoteUrl) }
        let before = LibraryStub.snapshot

        LibraryStub.reset()
        let request = LibraryChapterRefresh.Request(
            work: work(refs), preferredLanguage: "pt-BR", preferredSourceId: "nbr4a",
            latestKnownUploads: uploads(LibraryStub.newest.addingTimeInterval(-3 * 86_400))
        )
        let state = await LibraryChapterRefresh.load(request, filter: .portuguese, sources: lookup)
        let after = LibraryStub.snapshot

        #expect(after.requests == ["nbr4a/chapters?limit=\(LibraryChapterRefresh.recentLimit)"])
        #expect(state.chapters.count == LibraryChapterRefresh.recentLimit)
        #expect(state.chapters.allSatisfy { $0.sourceId == "nbr4a" })
        #expect(state.failures.isEmpty)
        #expect(before.requests.count == 8)
        // Pelo menos 90% a menos de bytes recebidos.
        #expect(after.bytes * 10 < before.bytes)
        print("NBR4_REFRESH bytes antes=\(before.bytes) depois=\(after.bytes) req antes=\(before.requests.count) depois=\(after.requests.count)")
    }

    /// Primeira sincronização precisa da lista inteira, mas continua sem a página da obra.
    @Test func firstSyncFetchesWholeListWithoutDetailPage() async throws {
        LibraryStub.reset()
        let request = LibraryChapterRefresh.Request(work: work([ref("nbr4a")]), preferredLanguage: "pt-BR")
        let state = await LibraryChapterRefresh.load(request, filter: .portuguese, sources: lookup)
        #expect(LibraryStub.snapshot.requests == ["nbr4a/chapters"])
        #expect(state.chapters.count == 300)
    }

    @Test func fallsBackToNextSourceWhenPreferredFails() async throws {
        let refs = ["nbr4a", "nbr4b", "nbr4c"].map { ref($0) }
        LibraryStub.reset(failing: ["nbr4a"])
        let request = LibraryChapterRefresh.Request(work: work(refs), preferredLanguage: "pt-BR", preferredSourceId: "nbr4a", latestKnownUploads: uploads(LibraryStub.newest.addingTimeInterval(-86_400)))
        let state = await LibraryChapterRefresh.load(request, filter: .portuguese, sources: lookup)
        let sourcesHit = LibraryStub.snapshot.requests.map { $0.split(separator: "/")[0] }
        #expect(sourcesHit.first == "nbr4a")
        #expect(sourcesHit.filter { $0 == "nbr4a" }.count >= 1)
        #expect(!sourcesHit.contains("nbr4c"))
        #expect(state.chapters.contains { $0.sourceId == "nbr4b" })
        #expect(state.failures.count == 1)
    }

    /// Fonte indisponível (sem implementação carregada) também passa para a próxima, sem rede.
    @Test func unavailableSourceFallsBack() async throws {
        LibraryStub.reset()
        let refs = [ref("sumiu"), ref("nbr4b")]
        let request = LibraryChapterRefresh.Request(work: work(refs), preferredLanguage: "pt-BR", preferredSourceId: "sumiu")
        let state = await LibraryChapterRefresh.load(request, filter: .portuguese, sources: lookup)
        #expect(LibraryStub.snapshot.requests == ["nbr4b/chapters"])
        #expect(state.failures.first?.contains("indisponível") == true)
        #expect(!state.chapters.isEmpty)
    }

    /// Capítulo novo só em outra fonte: o sinal de "Recentes" faz essa referência ser consultada.
    @Test func signaledRefInAnotherSourceIsStillFetched() async throws {
        let refs = ["nbr4a", "nbr4b", "nbr4c", "nbr4d"].map { ref($0) }
        LibraryStub.reset()
        let request = LibraryChapterRefresh.Request(
            work: work(refs), preferredLanguage: "pt-BR", preferredSourceId: "nbr4a",
            signals: [refs[2].id: signal(refs[2])], latestKnownUploads: uploads(LibraryStub.newest.addingTimeInterval(-86_400))
        )
        let state = await LibraryChapterRefresh.load(request, filter: .portuguese, sources: lookup)
        let hit = Set(LibraryStub.snapshot.requests.map { String($0.split(separator: "/")[0]) })
        #expect(hit == ["nbr4a", "nbr4c"])
        #expect(state.chapters.contains { $0.sourceId == "nbr4c" })

        LibraryStub.reset()
        let signalOnly = LibraryChapterRefresh.Request(
            work: work(refs), preferredLanguage: "pt-BR", preferredSourceId: "nbr4a",
            signals: [refs[2].id: signal(refs[2])], signalsOnly: true, latestKnownUploads: uploads(LibraryStub.newest.addingTimeInterval(-86_400))
        )
        _ = await LibraryChapterRefresh.load(signalOnly, filter: .portuguese, sources: lookup)
        #expect(LibraryStub.snapshot.requests.map { String($0.split(separator: "/")[0]) } == ["nbr4c"])
    }

    /// Duas obras da biblioteca com a mesma referência: uma ida à rede na rodada.
    @Test func roundFetchesSharedRefOnce() async throws {
        LibraryStub.reset()
        let round = LibraryChapterRefresh.Round()
        let first = LibraryChapterRefresh.Request(work: work([ref("nbr4a")]), preferredLanguage: "pt-BR")
        let second = LibraryChapterRefresh.Request(work: work([ref("nbr4b", "/outra"), ref("nbr4a")]), preferredLanguage: "pt-BR", preferredSourceId: "nbr4a")
        async let a = LibraryChapterRefresh.load(first, filter: .portuguese, round: round, sources: lookup)
        async let b = LibraryChapterRefresh.load(second, filter: .portuguese, round: round, sources: lookup)
        let (stateA, stateB) = await (a, b)
        #expect(LibraryStub.snapshot.requests == ["nbr4a/chapters"])
        #expect(stateA.chapters.count == stateB.chapters.count)
    }

    /// Lista dos mais recentes cheia e sem alcançar o que já está salvo: busca a lista inteira
    /// para não perder capítulo novo.
    @Test func truncatedRecentListFetchesFullList() async throws {
        LibraryStub.reset()
        let request = LibraryChapterRefresh.Request(
            work: work([ref("nbr4a")]), preferredLanguage: "pt-BR", latestKnownUploads: uploads(LibraryStub.newest.addingTimeInterval(-200 * 86_400))
        )
        let state = await LibraryChapterRefresh.load(request, filter: .portuguese, sources: lookup)
        #expect(LibraryStub.snapshot.requests == ["nbr4a/chapters?limit=100", "nbr4a/chapters"])
        #expect(state.chapters.count == 300)
    }

    @Test func roundSharesResponseButChecksEachWorksHistory() async {
        LibraryStub.reset()
        let ref = ref("nbr4a")
        let round = LibraryChapterRefresh.Round()
        let current = LibraryChapterRefresh.Request(
            work: work([ref]), preferredLanguage: "pt-BR",
            latestKnownUploads: [ref.id: LibraryStub.newest.addingTimeInterval(-86_400)]
        )
        var stale = current
        stale.latestKnownUploads[ref.id] = LibraryStub.newest.addingTimeInterval(-200 * 86_400)
        let recent = await LibraryChapterRefresh.load(current, filter: .portuguese, round: round, sources: lookup)
        let full = await LibraryChapterRefresh.load(stale, filter: .portuguese, round: round, sources: lookup)
        #expect(recent.chapters.count == 100)
        #expect(full.chapters.count == 300)
        #expect(recent.loadedSourceCount == 1)
        #expect(full.loadedSourceCount == 1)
        #expect(LibraryStub.snapshot.requests == ["nbr4a/chapters?limit=100", "nbr4a/chapters"])
    }

    @Test func reconciliationChecksAlternateSourcesEvenWithoutSignal() async {
        LibraryStub.reset()
        let refs = [ref("nbr4a"), ref("nbr4b")]
        let request = LibraryChapterRefresh.Request(work: work(refs), preferredLanguage: "pt-BR", reconcileAllSources: true)
        let state = await LibraryChapterRefresh.load(request, filter: .portuguese, sources: lookup)
        #expect(Set(LibraryStub.snapshot.requests) == ["nbr4a/chapters", "nbr4b/chapters"])
        #expect(Set(state.chapters.map(\.sourceId)) == ["nbr4a", "nbr4b"])
    }

    @Test func signalOutsideRecentPageFallsBackToFullList() async {
        LibraryStub.reset()
        let ref = ref("nbr4a")
        let request = LibraryChapterRefresh.Request(
            work: work([ref]), preferredLanguage: "pt-BR", signals: [ref.id: signal(ref, chapter: 199)],
            signalsOnly: true, latestKnownUploads: [ref.id: LibraryStub.newest]
        )
        let state = await LibraryChapterRefresh.load(request, filter: .portuguese, sources: lookup)
        #expect(state.chapters.contains { $0.chapterNumber == 199 })
        #expect(LibraryStub.snapshot.requests == ["nbr4a/chapters?limit=100", "nbr4a/chapters"])
    }

    @Test func sourceWithoutChapterEndpointOrMetadataRefreshUsesDetails() async throws {
        LibraryStub.reset()
        let html = LibraryChapterRefresh.Request(work: work([ref("nbr4html")]), preferredLanguage: "pt-BR")
        let state = await LibraryChapterRefresh.load(html, filter: .portuguese, sources: lookup)
        #expect(LibraryStub.snapshot.requests == ["nbr4html/detail", "nbr4html/chapters"])
        #expect(state.loadedSourceCount == 1)

        LibraryStub.reset()
        let metadata = LibraryChapterRefresh.Request(work: work([ref("nbr4a")]), preferredLanguage: "pt-BR", needsDetail: true)
        let withDetail = await LibraryChapterRefresh.load(metadata, filter: .portuguese, sources: lookup)
        #expect(LibraryStub.snapshot.requests == ["nbr4a/detail", "nbr4a/chapters"])
        #expect(withDetail.mergedDetail(filter: .portuguese) != nil)
    }

    @Test func truncationHeuristic() {
        let now = Date()
        let list = (0..<10).map { i in
            SourceChapterItem(remoteUrl: "/\(i)", name: "\(i)", chapterNumber: Double(i), orderIndex: i, uploadDate: now.addingTimeInterval(Double(-i) * 3_600))
        }
        // Sem referência salva: só desconfia da lista cheia.
        #expect(!LibraryChapterRefresh.isTruncated(list, limit: 20, latestKnown: nil))
        #expect(LibraryChapterRefresh.isTruncated(list, limit: 10, latestKnown: nil))
        // Com referência: vale a data, mesmo com a lista curta (fontes que mandam só os 3 últimos).
        #expect(LibraryChapterRefresh.isTruncated(list, limit: 100, latestKnown: now.addingTimeInterval(-86_400)))
        #expect(!LibraryChapterRefresh.isTruncated(list, limit: 10, latestKnown: now.addingTimeInterval(-9 * 3_600)))
    }
}

// MARK: - MangaDex: só o feed, no idioma da obra, só os mais recentes

private final class MangaDexStub: URLProtocol, @unchecked Sendable {
    static let host = "nbr4-mangadex.invalid"
    static let lock = NSLock()
    nonisolated(unsafe) static var requests: [URL] = []
    nonisolated(unsafe) static var bytes = 0
    nonisolated(unsafe) static var contentRating = "safe"

    static func reset(contentRating: String = "safe") {
        lock.withLock {
            requests = []
            bytes = 0
            self.contentRating = contentRating
        }
    }
    static var snapshot: (requests: [URL], bytes: Int) { lock.withLock { (requests, bytes) } }

    /// 600 capítulos: 200 pt-br, 300 en, 100 es (mais novos primeiro).
    static let feed: [[String: Any]] = (0..<600).map { i in
        let language = i % 3 == 0 ? "pt-br" : (i % 3 == 1 ? "en" : (i % 6 == 2 ? "es" : "en"))
        return [
            "id": "ch-\(i)",
            "attributes": [
                "chapter": "\(600 - i)", "volume": "\((600 - i) / 10)", "title": "Um título de capítulo qualquer",
                "translatedLanguage": language,
                "publishAt": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000 - Double(i) * 3_600)),
            ] as [String: Any],
            "relationships": [["type": "scanlation_group", "attributes": ["name": "Grupo Fixture"]]],
        ]
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var root: [String: Any]
        if url.path.hasSuffix("/feed") {
            let languages = Set(items.filter { $0.name == "translatedLanguage[]" }.compactMap(\.value))
            let limit = items.first { $0.name == "limit" }?.value.flatMap(Int.init) ?? 100
            let offset = items.first { $0.name == "offset" }?.value.flatMap(Int.init) ?? 0
            let matching = Self.feed.filter { chapter in
                guard !languages.isEmpty else { return true }
                return languages.contains((chapter["attributes"] as? [String: Any])?["translatedLanguage"] as? String ?? "")
            }
            root = ["data": Array(matching.dropFirst(offset).prefix(limit)), "total": matching.count]
        } else {
            root = ["data": [
                "id": "obra",
                "attributes": [
                    "title": ["en": "Obra"], "status": "ongoing", "tags": [],
                    "contentRating": Self.lock.withLock { Self.contentRating },
                    "description": ["en": String(repeating: "Sinopse longa. ", count: 400)],
                    "altTitles": [["pt-br": "Obra"]],
                ] as [String: Any],
                "relationships": [] as [Any],
            ] as [String: Any]]
        }
        let body = try! JSONSerialization.data(withJSONObject: root)
        Self.lock.withLock {
            Self.requests.append(url)
            Self.bytes += body.count
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json", "Cache-Control": "no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct MangaDexChapterListTests {
    @Test func chapterListChecksRatingAndFiltersLanguageAndLimit() async throws {
        let source = MangaDexSource(api: "https://\(MangaDexStub.host)", http: HTTPClient(protocolClasses: [MangaDexStub.self]))

        MangaDexStub.reset()
        let (_, all) = try await source.fetchDetails(remoteUrl: "obra")
        let before = MangaDexStub.snapshot
        #expect(all.count == 600)

        MangaDexStub.reset()
        let recent = try #require(try await source.fetchChapterList(remoteUrl: "obra", languages: ["pt-BR"], limit: 100))
        let after = MangaDexStub.snapshot
        #expect(after.requests.map(\.path) == ["/manga/obra", "/manga/obra/feed"])
        #expect(after.requests.first?.query == nil)
        let feedURL = try #require(after.requests.last)
        let query = feedURL.query ?? ""
        #expect(query.contains("translatedLanguage%5B%5D=pt-br") || query.contains("translatedLanguage[]=pt-br"))
        #expect(query.contains("limit=100"))
        let queryItems = URLComponents(url: feedURL, resolvingAgainstBaseURL: false)?.queryItems
        #expect(queryItems?.contains(URLQueryItem(name: "order[publishAt]", value: "desc")) == true)
        #expect(recent.count == 100)
        #expect(recent.allSatisfy { LanguageCode.base($0.language ?? "") == "pt" })
        #expect(recent.first?.chapterNumber == 600)
        #expect(after.bytes * 4 < before.bytes)
        print("NBR4_MANGADEX bytes antes=\(before.bytes) depois=\(after.bytes) req antes=\(before.requests.count) depois=\(after.requests.count)")

        // Sem limite: a lista inteira do idioma, com uma verificação da classificação.
        MangaDexStub.reset()
        let whole = try #require(try await source.fetchChapterList(remoteUrl: "obra", languages: ["pt-BR"], limit: nil))
        #expect(whole.count == 200)
        #expect(MangaDexStub.snapshot.requests.map(\.path) == ["/manga/obra", "/manga/obra/feed"])
    }

    @Test func restrictedWorkDoesNotRequestFeed() async throws {
        let source = MangaDexSource(api: "https://\(MangaDexStub.host)", http: HTTPClient(protocolClasses: [MangaDexStub.self]))
        MangaDexStub.reset(contentRating: "erotica")
        let chapters = try await source.fetchChapterList(remoteUrl: "obra", languages: ["pt-BR"], limit: 100)
        #expect(chapters == nil)
        #expect(MangaDexStub.snapshot.requests.map(\.path) == ["/manga/obra"])
    }

    @Test func apiLanguagesCoverRegionalVariants() {
        #expect(MangaDexSource.apiLanguages(["pt-BR"]) == ["pt-br", "pt"])
        #expect(MangaDexSource.apiLanguages(["en"]) == ["en"])
        #expect(MangaDexSource.apiLanguages([]).isEmpty)
    }
}

// MARK: - Quais obras entram na rodada

@MainActor
struct LibraryUpdateScopeTests {
    @Test func skipsCompletedAndCancelledAndThrottlesInactiveWorks() {
        let now = Date()
        let settings = UpdateSettings(defaults: UserDefaults(suiteName: "nbr4-\(UUID().uuidString)")!)
        #expect(settings.skipCompleted)
        #expect(settings.throttleInactive)

        let ongoing = Manga(sourceId: "s", remoteUrl: "/a", title: "A", status: 1, isFavorite: true)
        ongoing.lastReadAt = now.addingTimeInterval(-86_400)
        let cancelled = Manga(sourceId: "s", remoteUrl: "/b", title: "B", status: 3, isFavorite: true)
        let completed = Manga(sourceId: "s", remoteUrl: "/c", title: "C", status: 2, isFavorite: true)
        let stale = Manga(sourceId: "s", remoteUrl: "/d", title: "D", status: 1, isFavorite: true)
        stale.lastReadAt = now.addingTimeInterval(-60 * 86_400)
        let staleNeverRead = Manga(sourceId: "s", remoteUrl: "/e", title: "E", status: 1, isFavorite: true)
        staleNeverRead.favoriteAt = now.addingTimeInterval(-90 * 86_400)
        let all = [ongoing, cancelled, completed, stale, staleNeverRead]

        // Obras paradas verificadas há 1 dia esperam; a obra lida ontem sempre entra.
        let checked = [ongoing.id: now.addingTimeInterval(-3_600), stale.id: now.addingTimeInterval(-86_400), staleNeverRead.id: now.addingTimeInterval(-86_400)]
        let titles = LibraryUpdater.candidates(all, categoryId: nil, knownCategories: [], settings: settings, startedIds: [], lastChecked: checked, now: now).map(\.title)
        #expect(titles == ["A"])

        // Passou o intervalo (ou nunca foi verificada): entra.
        let later = [stale.id: now.addingTimeInterval(-4 * 86_400)]
        let titlesLater = LibraryUpdater.candidates(all, categoryId: nil, knownCategories: [], settings: settings, startedIds: [], lastChecked: later, now: now).map(\.title)
        #expect(Set(titlesLater) == ["A", "D", "E"])

        settings.throttleInactive = false
        settings.skipCompleted = false
        let everything = LibraryUpdater.candidates(all, categoryId: nil, knownCategories: [], settings: settings, startedIds: [], lastChecked: checked, now: now)
        #expect(everything.count == all.count)
    }

    /// Pedido de atualizar uma obra que chegou durante a rodada não refaz a obra que ela já atualizou.
    @Test func pendingRequestsSkipWorksRefreshedInTheRound() {
        #expect(LibraryUpdater.pendingAfterRound(["a", "b"], refreshed: ["a", "c"]) == ["b"])
        #expect(LibraryUpdater.pendingAfterRound(["a"], refreshed: []) == ["a"])
    }
}

// MARK: - NexusToons: os últimos capítulos vêm da busca (~1 KB), não dos detalhes cifrados

private final class NexusStub: URLProtocol, @unchecked Sendable {
    static let host = "nbr4-nexus.invalid"
    static let lock = NSLock()
    nonisolated(unsafe) static var paths: [String] = []
    nonisolated(unsafe) static var bytes = 0

    static func reset() { lock.withLock { paths = []; bytes = 0 } }
    static var snapshot: (paths: [String], bytes: Int) { lock.withLock { (paths, bytes) } }

    static func chapter(_ number: Int) -> [String: Any] {
        ["id": 1_000 + number, "number": "\(number)", "title": NSNull(),
         "createdAt": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000 + Double(number) * 86_400))]
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let root: [String: Any]
        if url.path == "/api/mangas" {
            root = ["data": [
                ["slug": "outra-obra", "title": "Outra", "chapters": [Self.chapter(9)]],
                ["slug": "obra-longa", "title": "Obra Longa", "chapters": [Self.chapter(498), Self.chapter(500), Self.chapter(499)]],
            ], "page": 1, "pages": 1]
        } else {
            // Detalhes: todos os capítulos (como a resposta real, que passa de 1 MB em obras longas).
            root = ["slug": "obra-longa", "title": "Obra Longa", "status": "ongoing",
                    "description": String(repeating: "Sinopse. ", count: 200),
                    "chapters": (1...500).reversed().map { Self.chapter($0) }]
        }
        let body = try! JSONSerialization.data(withJSONObject: root)
        Self.lock.withLock { Self.paths.append(url.path); Self.bytes += body.count }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json", "Cache-Control": "no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct NexusToonsChapterListTests {
    private let source = NexusToonsSource(baseUrl: "https://\(NexusStub.host)", http: HTTPClient(protocolClasses: [NexusStub.self]))

    private func request(latestKnown: Date) -> LibraryChapterRefresh.Request {
        let ref = WorkSourceRef(sourceId: "nexustoons", sourceName: "NexusToons", remoteUrl: "obra-longa", title: "Obra Longa", coverUrl: nil, languages: ["pt-BR"])
        return LibraryChapterRefresh.Request(
            work: UnifiedWork(ref: ref), preferredLanguage: "pt-BR",
            latestKnownUploads: [ref.id: latestKnown]
        )
    }

    @Test func recentChaptersComeFromSearchListing() async throws {
        let source = self.source
        NexusStub.reset()
        _ = try await source.fetchDetails(remoteUrl: "obra-longa")
        let before = NexusStub.snapshot

        NexusStub.reset()
        // Já tem até o 499: a listagem (500, 499, 498) alcança o que está salvo.
        let known = Date(timeIntervalSince1970: 1_800_000_000 + 499 * 86_400)
        let state = await LibraryChapterRefresh.load(request(latestKnown: known), filter: .portuguese, sources: { _ in source })
        let after = NexusStub.snapshot
        #expect(after.paths == ["/api/mangas"])
        #expect(state.chapters.map(\.chapterNumber) == [500, 499, 498])
        #expect(state.chapters.map(\.remoteUrl) == ["1500", "1499", "1498"])
        #expect(state.partialRefs == ["nexustoons:obra-longa"])
        #expect(after.bytes * 20 < before.bytes)
    }

    /// Mais de 3 capítulos novos desde a última vez: a listagem não basta e os detalhes são baixados.
    @Test func gapFallsBackToDetails() async throws {
        let source = self.source
        NexusStub.reset()
        let known = Date(timeIntervalSince1970: 1_800_000_000 + 490 * 86_400)
        let state = await LibraryChapterRefresh.load(request(latestKnown: known), filter: .portuguese, sources: { _ in source })
        #expect(NexusStub.snapshot.paths == ["/api/mangas", "/api/manga/obra-longa"])
        #expect(state.chapters.count == 500)
        #expect(state.partialRefs.isEmpty)
    }
}

// MARK: - Lista parcial não bagunça a ordem salva

@MainActor
struct PartialChapterOrderTests {
    @Test func alignKeepsSavedIndexesAndPutsNewOnesBefore() {
        let saved = (1...10).map { n in
            Chapter(mangaId: "m", remoteUrl: "/\(n)", name: "\(n)", chapterNumber: Double(n), orderIndex: 10 - n, sourceId: "s")
        }
        let partial = [12, 11, 10, 9].enumerated().map { index, n in
            SourceChapterItem(remoteUrl: "/\(n)", name: "\(n)", chapterNumber: Double(n), orderIndex: index, sourceId: "s")
        }
        let aligned = ChapterStore.alignPartialOrder(partial, existing: saved)
        #expect(aligned.map(\.orderIndex) == [-2, -1, 0, 1])

        let disjoint = ChapterStore.alignPartialOrder([partial[0], partial[1]], existing: saved.filter { $0.chapterNumber < 5 })
        // Nada em comum (capítulos 1–4 salvos, índices 9…6): os novos vêm antes do menor índice.
        #expect(disjoint.map(\.orderIndex) == [4, 5])
    }

    @Test func aReleaseBetweenSavedChaptersShiftsFollowingIndexes() {
        let saved = [12.0, 11.0, 10.0, 9.0].enumerated().map { index, number in
            Chapter(mangaId: "m", remoteUrl: "/\(number)", name: "\(number)", chapterNumber: number, orderIndex: index, sourceId: "s")
        }
        let partial = [11.0, 10.5, 10.0].enumerated().map { index, number in
            SourceChapterItem(remoteUrl: "/\(number)", name: "\(number)", chapterNumber: number, orderIndex: index, sourceId: "s")
        }
        let aligned = ChapterStore.alignPartialOrder(partial, existing: saved)
        #expect(aligned.map(\.orderIndex) == [1, 2, 3])
        #expect(saved.map(\.orderIndex) == [0, 1, 3, 4])
    }

    @Test func recentHistoryRequiresSyncForTheSameReferenceAndLanguage() async throws {
        let schema = ModelStore.schema
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let known = Date(timeIntervalSince1970: 1_800_000_000)
        func insert(_ id: String, ref: String, language: String, days: Int, synced: Bool) {
            let date = known.addingTimeInterval(Double(days) * 86_400)
            let chapter = Chapter(mangaId: "m", remoteUrl: id, name: id, chapterNumber: 1, orderIndex: 0,
                                  uploadDate: date, sourceId: "s", language: language, mangaRemoteUrl: ref)
            if synced { chapter.dateFetch = known }
            context.insert(chapter)
        }
        insert("pt1", ref: "/obra-a", language: "pt-BR", days: 0, synced: true)
        insert("en1", ref: "/obra-a", language: "en", days: 1, synced: true)
        insert("pt2", ref: "/obra-a", language: "pt-BR", days: 2, synced: false)
        insert("pt3", ref: "/obra-b", language: "pt", days: -1, synced: true)
        try context.save()

        let history = await LibraryUpdater.latestKnownUploads(container: container, languages: ["m": "pt-BR"])
        #expect(history["m"] == ["s:/obra-a": known, "s:/obra-b": known.addingTimeInterval(-86_400)])
    }

    @Test func partialUpdatePersistsNewChaptersWithoutTies() async throws {
        let schema = ModelStore.schema
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let manga = Manga(sourceId: "s", remoteUrl: "/a", title: "A", isFavorite: true)
        manga.favoriteAt = Date(timeIntervalSinceNow: -30 * 86_400)
        manga.preferredLanguage = "pt-BR"
        context.insert(manga)
        func chapter(_ n: Int, index: Int) -> SourceChapterItem {
            SourceChapterItem(remoteUrl: "/\(n)", name: "Capítulo \(n)", chapterNumber: Double(n), orderIndex: index,
                              uploadDate: Date(timeIntervalSinceNow: Double(n - 20) * 86_400), language: "pt-BR", sourceId: "s", mangaRemoteUrl: "/a")
        }
        ChapterStore.sync(["pt-BR": (1...10).reversed().enumerated().map { chapter($1, index: $0) }], manga: manga, context: context)
        try context.save()

        let work = UnifiedWork(libraryManga: manga)
        let ref = try #require(work.refs.first)
        var state = WorkLoadState(work: work)
        state.addChapters(ref: ref, sourceLanguage: "pt-BR", chapters: [12, 11, 10].enumerated().map { chapter($1, index: $0) }, partial: true)
        let results = await LibraryUpdater.persist([(mangaId: manga.id, state: state)], container: container, now: Date(),
                                                   refreshMetadata: false, filter: .portuguese)
        let new = try results[0].get()
        #expect(Set(new.map(\.chapterNumber)) == [11, 12])

        let records = try ModelContext(container).fetch(FetchDescriptor<Chapter>()).sorted { $0.orderIndex < $1.orderIndex }
        #expect(records.map(\.chapterNumber) == (1...12).reversed().map(Double.init))
        #expect(Set(records.map(\.orderIndex)).count == 12)
    }
}
