import Foundation
import Testing
import UIKit
@testable import MihonReader

/// Servidor falso das fontes de teste do catálogo: listagens, páginas de obra e capas.
/// Conta requisições e bytes por tipo, para provar quanto o Explorar deixa de baixar.
final class LeanFeedServer: URLProtocol, @unchecked Sendable {
    static let host = "nbr2-feed.invalid"
    static let lock = NSLock()
    static var requests: [String: Int] = [:]
    static var bytes: [String: Int] = [:]
    static let listingBody = Data(repeating: 0x61, count: 2_000)
    static let metadataBody = Data(repeating: 0x62, count: 5_000)

    static func reset() {
        lock.withLock {
            requests = [:]
            bytes = [:]
        }
    }

    static func count(_ kind: String) -> Int { lock.withLock { requests[kind, default: 0] } }
    static func served(_ kind: String) -> Int { lock.withLock { bytes[kind, default: 0] } }

    /// Capa com faixas de cinza derivadas de `art`: a mesma arte em endereços diferentes dá a mesma impressão digital.
    static func cover(art: Int) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 90, height: 120)).pngData { ctx in
            var seed = UInt64(art) &* 6364136223846793005 &+ 1442695040888963407
            for band in 0..<9 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let gray = band == 0 ? 0 : band == 1 ? 1 : CGFloat(seed >> 56) / 255
                UIColor(white: gray, alpha: 1).setFill()
                ctx.fill(CGRect(x: band * 10, y: 0, width: 10, height: 120))
            }
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let kind = url.pathComponents.dropFirst().first ?? "?"
        let body: Data
        switch kind {
        case "list": body = Self.listingBody
        case "meta": body = Self.metadataBody
        default:
            let art = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "art" }?.value.flatMap(Int.init) ?? 0
            body = Self.cover(art: art)
        }
        Self.lock.withLock {
            Self.requests[kind, default: 0] += 1
            Self.bytes[kind, default: 0] += body.count
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Cache-Control": "no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Fonte que passa pelo servidor falso em cada listagem e página de obra.
private final class LeanSource: MangaSource, @unchecked Sendable {
    let id: String
    var name: String { id }
    let language = "all"
    let baseUrl = ""
    let pages: [[SourceMangaItem]]
    let adultIds: Set<String>

    init(id: String, pages: [[SourceMangaItem]], adultIds: Set<String> = []) {
        self.id = id
        self.pages = pages
        self.adultIds = adultIds
    }

    private func get(_ path: String) async throws {
        let url = URL(string: "https://\(LeanFeedServer.host)/\(path)")!
        _ = try await URLSession.shared.data(from: url)
    }

    func fetchPopular(page: Int) async throws -> SourceMangaPage {
        try await get("list/\(id)/\(page)")
        guard page <= pages.count else { return .empty }
        return SourceMangaPage(items: pages[page - 1], hasNextPage: page < pages.count)
    }
    func fetchLatest(page: Int) async throws -> SourceMangaPage { .empty }
    func search(query: String, page: Int) async throws -> SourceMangaPage { try await fetchPopular(page: page) }
    func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        (try await fetchMetadata(remoteUrl: remoteUrl), [])
    }
    func fetchMetadata(remoteUrl: String) async throws -> SourceMangaDetail {
        try await get("meta/\(id)\(remoteUrl)")
        return SourceMangaDetail(remoteUrl: remoteUrl, title: remoteUrl,
                                 genres: adultIds.contains(remoteUrl) ? ["Adult"] : ["Action"])
    }
    func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] { [] }
}

/// Títulos sem palavras em comum (nenhuma candidata a fusão entre eles).
private func uniqueTitle() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "")
}

private func items(source: String, count: Int, run: String, fullMetadata: Bool) -> [SourceMangaItem] {
    (0..<count).map { index in
        SourceMangaItem(sourceId: source, remoteUrl: "/\(index)", title: uniqueTitle(),
                        coverUrl: "https://\(LeanFeedServer.host)/cover/\(run)/\(source)/\(index)?art=\(index + 1000)",
                        hasFullMetadata: fullMetadata)
    }
}

@MainActor
private func waitUntil(_ condition: () -> Bool, timeout: Int = 3000) async throws {
    for _ in 0..<timeout where !condition() {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

@Suite(.serialized)
@MainActor
struct CatalogLeanTests {
    /// Antes: as 4 páginas inteiras (160 obras) eram verificadas, abrindo 160 páginas de obra e
    /// baixando 160 capas. Agora só as 60 da meta, e nenhuma capa sem candidata a fusão.
    @Test func popularVerifiesOnlyWhatTheTargetNeeds() async throws {
        LeanFeedServer.reset()
        URLProtocol.registerClass(LeanFeedServer.self)
        defer { URLProtocol.unregisterClass(LeanFeedServer.self) }
        let run = UUID().uuidString
        let sources = (0..<4).map { index in
            let id = "\(run)-\(index)"
            return LeanSource(id: id, pages: [items(source: id, count: 40, run: run, fullMetadata: false)])
        }
        let feed = CatalogFeed(testSources: sources)
        feed.reset(filter: .all, mode: .popular)
        try await waitUntil { feed.works.count >= 60 && !feed.isLoading }
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(feed.works.count == 60)
        #expect(!feed.isLoading)
        #expect(!feed.isExhausted)
        #expect(LeanFeedServer.count("list") == 4)
        #expect(LeanFeedServer.count("meta") == 60)
        #expect(LeanFeedServer.count("cover") == 0)
        let firstLoad = LeanFeedServer.served("list") + LeanFeedServer.served("meta") + LeanFeedServer.served("cover")
        // Teto: antes eram 4 × 2 KB + 160 × 5 KB + 160 capas.
        #expect(firstLoad <= 4 * 2_000 + 60 * 5_000)
        print("NBR2_FIRST_LOAD bytes=\(firstLoad) meta=\(LeanFeedServer.count("meta")) covers=\(LeanFeedServer.count("cover"))")

        // A rolagem continua trazendo o resto, sem pedir as páginas de novo.
        feed.requestMore()
        try await waitUntil { feed.works.count >= 105 && !feed.isLoading }
        #expect(feed.works.count == 105)
        #expect(LeanFeedServer.count("list") == 4)
        #expect(LeanFeedServer.count("meta") == 105)
    }

    /// A capa só é baixada quando pode decidir uma fusão; a fusão por capa continua acontecendo.
    @Test(arguments: [false, true])
    func coverFingerprintOnlyForFusionCandidates(withCachedMetadata: Bool) async throws {
        LeanFeedServer.reset()
        ImageSessionStub.install()
        URLProtocol.registerClass(LeanFeedServer.self)
        defer { URLProtocol.unregisterClass(LeanFeedServer.self) }
        let run = UUID().uuidString
        let a = "\(run)-a", b = "\(run)-b"
        // Mesma arte (art=7) em endereços diferentes; títulos só com uma palavra distintiva em comum.
        let first = SourceMangaItem(sourceId: a, remoteUrl: "/k", title: "Kagurabachi Saga",
                                    coverUrl: "https://\(LeanFeedServer.host)/cover/\(run)/a/k?art=7", hasFullMetadata: true)
        let second = SourceMangaItem(sourceId: b, remoteUrl: "/k", title: "Kagurabachi",
                                     coverUrl: "https://\(LeanFeedServer.host)/cover/\(run)/b/k?art=7", hasFullMetadata: true)
        if withCachedMetadata {
            for item in [first, second] {
                MetadataCache.shared.store(
                    refId: item.id,
                    altTitles: [],
                    genres: [],
                    coverUrl: item.coverUrl,
                    coverHash: nil
                )
            }
        }
        let sources = [
            LeanSource(id: a, pages: [[first] + items(source: a, count: 10, run: run, fullMetadata: true)]),
            LeanSource(id: b, pages: [[second] + items(source: b, count: 10, run: run, fullMetadata: true)]),
        ]
        let feed = CatalogFeed(testSources: sources)
        feed.canMergeIdentities = { _ in .allow(preferredID: nil) }
        feed.reset(filter: .all, mode: .popular)
        // A publicação vem logo depois de esgotar: espera a dupla aparecer unida.
        try await waitUntil { feed.isExhausted && feed.works.contains { $0.refs.count == 2 } }

        #expect(feed.isExhausted)
        #expect(feed.works.count == 21)
        let merged = feed.works.first { $0.refs.count == 2 }
        #expect(merged.map { Set($0.refs.map(\.sourceId)) } == [a, b])
        // Só as duas capas da dupla; as 20 obras sem candidata não baixam capa.
        #expect(LeanFeedServer.count("cover") == 2)
        #expect(LeanFeedServer.count("meta") == 0)
    }

    @Test func catalogPageCacheSeparatesLanguageAndSearchQuery() throws {
        let cache = CatalogPageCache()
        let source = "test-scoped"
        let query = CatalogFeed.Mode.search("a+b")
        let portuguese = try #require(CatalogPageCache.key(sourceId: source, mode: query, filter: .portuguese, page: 1))
        let all = try #require(CatalogPageCache.key(sourceId: source, mode: query, filter: .all, page: 1))
        let otherQuery = try #require(
            CatalogPageCache.key(sourceId: source, mode: .search("a b"), filter: .portuguese, page: 1)
        )
        let page = SourceMangaPage(
            items: items(source: source, count: 1, run: UUID().uuidString, fullMetadata: true),
            hasNextPage: false
        )
        cache.store(page, for: portuguese)
        #expect(cache.page(for: portuguese) != nil)
        #expect(cache.page(for: all) == nil)
        #expect(cache.page(for: otherQuery) == nil)

        cache.store(page, for: all)
        cache.invalidate(sourceIds: [source], mode: query, filter: .portuguese)
        #expect(cache.page(for: portuguese) == nil)
        #expect(cache.page(for: all) != nil)
    }

    /// Reabrir o Explorar reaproveita listagens e metadados; puxar para atualizar pede de novo.
    @Test func reopenReusesListingsAndVerifiedMetadata() async throws {
        LeanFeedServer.reset()
        URLProtocol.registerClass(LeanFeedServer.self)
        defer { URLProtocol.unregisterClass(LeanFeedServer.self) }
        let run = UUID().uuidString
        let sources = (0..<3).map { index in
            let id = "\(run)-\(index)"
            return LeanSource(id: id, pages: [items(source: id, count: 10, run: run, fullMetadata: false)])
        }
        let feed = CatalogFeed(testSources: sources, pageCache: CatalogPageCache())
        feed.reset(filter: .all, mode: .popular)
        try await waitUntil { feed.isExhausted && feed.works.count == 30 }
        #expect(feed.works.count == 30)
        #expect(LeanFeedServer.count("list") == 3)
        #expect(LeanFeedServer.count("meta") == 30)
        let firstBytes = LeanFeedServer.served("list") + LeanFeedServer.served("meta")

        feed.reset(filter: .all, mode: .popular)
        try await waitUntil { feed.isExhausted && feed.works.count == 30 }
        #expect(feed.works.count == 30)
        #expect(LeanFeedServer.served("list") + LeanFeedServer.served("meta") == firstBytes)

        feed.reset(filter: .all, mode: .popular, refresh: true)
        try await waitUntil { feed.isExhausted && feed.works.count == 30 }
        #expect(feed.works.count == 30)
        #expect(LeanFeedServer.count("list") == 6)
        // Os metadados verificados continuam valendo (cache de 14 dias).
        #expect(LeanFeedServer.count("meta") == 30)
    }

    /// Verificar menos não afrouxa o bloqueio +18: a tag vinda da página da obra ainda esconde.
    @Test func adultTagFromWorkPageStillBlocksWithinTarget() async throws {
        LeanFeedServer.reset()
        URLProtocol.registerClass(LeanFeedServer.self)
        defer { URLProtocol.unregisterClass(LeanFeedServer.self) }
        let run = UUID().uuidString
        let id = "\(run)-adult"
        let listing = items(source: id, count: 80, run: run, fullMetadata: false)
        let adult = Set(listing.prefix(10).map(\.remoteUrl))
        let feed = CatalogFeed(testSources: [LeanSource(id: id, pages: [listing], adultIds: adult)])
        feed.reset(filter: .all, mode: .popular)
        try await waitUntil { feed.works.count >= 60 && !feed.isLoading }
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(feed.works.count == 60)
        #expect(feed.blockedCount == 10)
        #expect(feed.works.allSatisfy { !adult.contains($0.refs[0].remoteUrl) })
        #expect(LeanFeedServer.count("meta") == 70)
    }
}

struct WorkMergerCoverCandidateTests {
    @Test func candidatesNeedSharedWordsFromAnotherSource() {
        var merger = WorkMerger()
        merger.add(SourceMangaItem(sourceId: "a", remoteUrl: "/1", title: "Kagurabachi Saga", coverUrl: nil), sourceName: "A")
        merger.add(SourceMangaItem(sourceId: "a", remoteUrl: "/2", title: "Torre Vermelha", coverUrl: nil), sourceName: "A")

        let unrelated = SourceMangaItem(sourceId: "b", remoteUrl: "/9", title: "Xyzzy Quux", coverUrl: nil)
        #expect(merger.coverCandidates(for: unrelated).isEmpty)
        let sameSource = SourceMangaItem(sourceId: "a", remoteUrl: "/3", title: "Kagurabachi", coverUrl: nil)
        #expect(merger.coverCandidates(for: sameSource).isEmpty)
        let otherSource = SourceMangaItem(sourceId: "b", remoteUrl: "/3", title: "Kagurabachi", coverUrl: nil)
        #expect(merger.coverCandidates(for: otherSource) == [0])
    }

    @Test func lateHashStillEnablesCoverFusion() {
        var merger = WorkMerger()
        let first = SourceMangaItem(sourceId: "a", remoteUrl: "/1", title: "Kagurabachi Saga", coverUrl: nil)
        merger.add(first, sourceName: "A")
        #expect(!merger.hasCoverHash(refId: first.id))
        merger.registerCoverHash(0x0F0F_F0F0_1234_5678, refId: first.id, sourceId: "a")
        #expect(merger.hasCoverHash(refId: first.id))
        let second = SourceMangaItem(sourceId: "b", remoteUrl: "/1", title: "Kagurabachi", coverUrl: nil)
        merger.add(second, sourceName: "B", coverHash: 0x0F0F_F0F0_1234_5679)
        #expect(merger.works.count == 1)
    }
}
