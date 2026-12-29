import Foundation
import Testing
@testable import MihonReader

/// Servidor falso das fontes: conta requisições e bytes de corpo servidos e responde 304
/// quando o validador enviado ainda vale. Só entra nas sessões que o listam em `protocolClasses`.
private final class FakeSourceServer: URLProtocol, @unchecked Sendable {
    struct Log {
        var requests = 0
        var bodyBytes = 0
        var notModified = 0
        var lastHeaders: [String: String] = [:]
    }

    static let lock = NSLock()
    static var logs: [String: Log] = [:]
    /// Versão do conteúdo de cada caminho (capítulo novo = versão nova).
    static var versions: [String: Int] = [:]

    static func log(_ path: String) -> Log { lock.withLock { logs[path] ?? Log() } }
    static func bump(_ path: String) { lock.withLock { versions[path, default: 1] += 1 } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "nbr3-cache.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let path = url.path
        let headers = request.allHTTPHeaderFields ?? [:]
        let version = Self.lock.withLock { Self.versions[path, default: 1] }
        let body = Data(("<html>\(path) v\(version) " + String(repeating: "x", count: 20_000) + "</html>").utf8)
        var fields = ["Content-Type": "text/html", "Cache-Control": "public, max-age=600"]
        var status = 200
        var payload = body

        switch path {
        case "/etag":
            fields["ETag"] = "\"v\(version)\""
            if headers["If-None-Match"] == "\"v\(version)\"" { status = 304; payload = Data() }
        case "/no-store", "/vary-star", "/set-cookie", "/no-cache", "/304-no-store":
            fields["ETag"] = "\"v\(version)\""
            if headers["If-None-Match"] == "\"v\(version)\"" { status = 304; payload = Data() }
            switch path {
            case "/no-store": fields["Cache-Control"] = "PUBLIC, No-Store"
            case "/vary-star": fields["Vary"] = "Accept-Encoding, *"
            case "/set-cookie": fields["Set-Cookie"] = "session=fixture; Path=/; Secure"
            case "/no-cache": fields["Cache-Control"] = "public, max-age=600, no-cache"
            case "/304-no-store" where status == 304: fields["Cache-Control"] = "no-store"
            default: break
            }
        case "/short-max-age":
            fields["Cache-Control"] = "max-age=60"
            fields["Age"] = "50"
        case "/expired":
            fields["Cache-Control"] = nil
            fields["Expires"] = "Wed, 02 Dec 2026 10:00:00 GMT"
        case "/last-modified":
            let stamp = "Wed, 0\(version) Dec 2026 10:00:00 GMT"
            fields["Last-Modified"] = stamp
            if headers["If-Modified-Since"] == stamp { status = 304; payload = Data() }
        case "/challenge":
            payload = Data("<html><title>Just a moment...</title></html>".utf8)
        case "/error":
            status = 500
        default:
            break
        }

        Self.lock.withLock {
            var log = Self.logs[path] ?? Log()
            log.requests += 1
            log.bodyBytes += payload.count
            if status == 304 { log.notModified += 1 }
            log.lastHeaders = headers
            Self.logs[path] = log
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !payload.isEmpty { client?.urlProtocol(self, didLoad: payload) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 2_000_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

/// NBR-3: cache HTTP próprio com janela de frescor e revalidação condicional (304).
@Suite(.serialized)
struct HTTPCacheTests {
    private let clock = TestClock()
    private let base = "https://nbr3-cache.invalid"

    private func makeClient(directory: URL? = nil, cookies: [HTTPCookie] = []) -> HTTPClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeSourceServer.self]
        config.urlCache = nil
        for cookie in cookies {
            config.httpCookieStorage?.setCookie(cookie)
        }
        let clock = clock
        return HTTPClient(configuration: config, responseCache: HTTPResponseCache(directory: directory, now: { clock.now }))
    }

    private func reset(_ paths: String...) {
        FakeSourceServer.lock.withLock {
            for p in paths {
                FakeSourceServer.logs[p] = nil
                FakeSourceServer.versions[p] = nil
            }
        }
    }

    @Test func secondRequestInsideWindowSkipsNetwork() async throws {
        let client = makeClient()
        let p = "/plain-\(UUID().uuidString)"
        let (first, _) = try await client.data(base + p)
        let (second, _) = try await client.data(base + p)
        #expect(first == second)
        #expect(FakeSourceServer.log(p).requests == 1)
        // Antes (sem cache) seriam 2 corpos; agora 1.
        #expect(FakeSourceServer.log(p).bodyBytes == first.count)
    }

    @Test func expiredWindowWithoutValidatorsDownloadsAgain() async throws {
        let client = makeClient()
        let p = "/plain-\(UUID().uuidString)"
        _ = try await client.data(base + p)
        clock.advance(HTTPClient.freshness(for: .catalog) + 1)
        _ = try await client.data(base + p)
        #expect(FakeSourceServer.log(p).requests == 2)
    }

    @Test func etagTurnsIntoBodylessNotModified() async throws {
        reset("/etag")
        let client = makeClient()
        let (first, _) = try await client.data(base + "/etag")
        clock.advance(HTTPClient.freshness(for: .catalog) + 1)
        let (second, _) = try await client.data(base + "/etag")
        let log = FakeSourceServer.log("/etag")
        #expect(second == first)
        #expect(log.requests == 2)
        #expect(log.notModified == 1)
        #expect(log.lastHeaders["If-None-Match"] == "\"v1\"")
        // Só o primeiro corpo trafegou; o 304 não tem corpo.
        #expect(log.bodyBytes == first.count)
        // O 304 renova a janela: a terceira nem vai à rede.
        _ = try await client.data(base + "/etag")
        #expect(FakeSourceServer.log("/etag").requests == 2)
    }

    @Test func lastModifiedTurnsIntoNotModified() async throws {
        reset("/last-modified")
        let client = makeClient()
        let (first, _) = try await client.data(base + "/last-modified")
        clock.advance(HTTPClient.freshness(for: .catalog) + 1)
        let (second, _) = try await client.data(base + "/last-modified")
        let log = FakeSourceServer.log("/last-modified")
        #expect(second == first)
        #expect(log.notModified == 1)
        #expect(log.bodyBytes == first.count)
    }

    @Test func forcedRefreshRevalidatesInsideWindow() async throws {
        reset("/etag")
        let client = makeClient()
        let (first, _) = try await client.data(base + "/etag")
        let (second, _) = try await HTTPClient.$cacheMode.withValue(.revalidate) {
            try await client.data(base + "/etag")
        }
        let log = FakeSourceServer.log("/etag")
        #expect(second == first)
        #expect(log.requests == 2)
        #expect(log.notModified == 1)
    }

    @Test func newChapterAppearsAfterWindowAndOnForcedRefresh() async throws {
        reset("/etag")
        let client = makeClient()
        let (v1, _) = try await client.data(base + "/etag")
        FakeSourceServer.bump("/etag")
        // Atualização manual dentro da janela já vê a versão nova.
        let (v2, _) = try await HTTPClient.$cacheMode.withValue(.revalidate) {
            try await client.data(base + "/etag")
        }
        #expect(v1 != v2)
        #expect(String(decoding: v2, as: UTF8.self).contains("v2"))
        // A versão nova substituiu a velha no cache.
        let (cached, _) = try await client.data(base + "/etag")
        #expect(cached == v2)
        // Atualização automática: no máximo a janela de atraso.
        FakeSourceServer.bump("/etag")
        clock.advance(HTTPClient.freshness(for: .catalog) + 1)
        let (v3, _) = try await client.data(base + "/etag")
        #expect(String(decoding: v3, as: UTF8.self).contains("v3"))
    }

    @Test func postChallengeAndErrorsAreNeverCached() async throws {
        reset("/challenge", "/error")
        let client = makeClient()
        let p = "/plain-\(UUID().uuidString)"
        _ = try await client.postForm(base + p, fields: [("q", "a")])
        _ = try await client.postForm(base + p, fields: [("q", "a")])
        #expect(FakeSourceServer.log(p).requests == 2)

        _ = try await client.data(base + "/challenge")
        _ = try await client.data(base + "/challenge")
        #expect(FakeSourceServer.log("/challenge").requests == 2)

        for _ in 0..<2 {
            await #expect(throws: HTTPError.badStatus(500)) { try await client.data(base + "/error") }
        }
        #expect(FakeSourceServer.log("/error").requests == 2)
    }

    @Test func serviceRequestsSkipTheWindow() async throws {
        let client = makeClient()
        let p = "/plain-\(UUID().uuidString)"
        _ = try await client.data(base + p, category: .service)
        _ = try await client.data(base + p, category: .service)
        #expect(FakeSourceServer.log(p).requests == 2)
    }

    @Test func differentHeadersAreDifferentEntries() async throws {
        let client = makeClient()
        let p = "/plain-\(UUID().uuidString)"
        _ = try await client.data(base + p, headers: ["Referer": "https://a.invalid/"])
        _ = try await client.data(base + p, headers: ["Referer": "https://b.invalid/"])
        _ = try await client.data(base + p, headers: ["Referer": "https://a.invalid/"])
        #expect(FakeSourceServer.log(p).requests == 2)
    }

    @Test func validatorsSurviveRelaunch() async throws {
        reset("/etag")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nbr3-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (first, _) = try await makeClient(directory: directory).data(base + "/etag")
        clock.advance(24 * 3600)
        // Cliente novo (app reaberto no dia seguinte): o disco ainda tem corpo + ETag.
        let (second, _) = try await makeClient(directory: directory).data(base + "/etag")
        let log = FakeSourceServer.log("/etag")
        #expect(second == first)
        #expect(log.notModified == 1)
        #expect(log.bodyBytes == first.count)
    }

    @Test func cacheRestrictionsPreventStorage() async throws {
        let paths = ["/no-store", "/vary-star", "/set-cookie"]
        reset("/no-store", "/vary-star", "/set-cookie")
        let client = makeClient()
        for p in paths {
            let (first, _) = try await client.data(base + p)
            let (second, _) = try await client.data(base + p)
            let log = FakeSourceServer.log(p)
            #expect(second == first)
            #expect(log.requests == 2)
            #expect(log.bodyBytes == first.count * 2)
            #expect(log.lastHeaders["If-None-Match"] == nil)
        }
    }

    @Test func authorizationCookieAndRequestNoStoreBypassCache() async throws {
        let client = makeClient()
        for headers in [
            ["Authorization": "Bearer fixture"],
            ["Cookie": "session=fixture"],
            ["Cache-Control": "no-store"]
        ] {
            let p = "/plain-\(UUID().uuidString)"
            _ = try await client.data(base + p, headers: headers)
            _ = try await client.data(base + p, headers: headers)
            #expect(FakeSourceServer.log(p).requests == 2)
        }
    }

    @Test func automaticallyAttachedCookieBypassesCache() async throws {
        let cookie = try #require(HTTPCookie(properties: [
            .name: "session", .value: "fixture", .domain: "nbr3-cache.invalid", .path: "/"
        ]))
        let client = makeClient(cookies: [cookie])
        let p = "/plain-\(UUID().uuidString)"
        _ = try await client.data(base + p)
        _ = try await client.data(base + p)
        #expect(FakeSourceServer.log(p).requests == 2)
    }

    @Test func noCacheRevalidatesEveryTimeWithoutDownloadingBody() async throws {
        reset("/no-cache")
        let client = makeClient()
        let (first, _) = try await client.data(base + "/no-cache")
        let (second, _) = try await client.data(base + "/no-cache")
        let (third, _) = try await client.data(base + "/no-cache")
        let log = FakeSourceServer.log("/no-cache")
        #expect(second == first)
        #expect(third == first)
        #expect(log.requests == 3)
        #expect(log.notModified == 2)
        #expect(log.bodyBytes == first.count)
    }

    @Test func serverFreshnessAndAgeCapTheWindow() async throws {
        reset("/short-max-age", "/expired")
        let client = makeClient()
        _ = try await client.data(base + "/short-max-age")
        clock.advance(9)
        _ = try await client.data(base + "/short-max-age")
        #expect(FakeSourceServer.log("/short-max-age").requests == 1)
        clock.advance(2)
        _ = try await client.data(base + "/short-max-age")
        #expect(FakeSourceServer.log("/short-max-age").requests == 2)
        _ = try await client.data(base + "/expired")
        _ = try await client.data(base + "/expired")
        #expect(FakeSourceServer.log("/expired").requests == 2)
    }

    @Test func noStoreOnNotModifiedRetriesWithoutValidators() async throws {
        reset("/304-no-store")
        let client = makeClient()
        let (first, _) = try await client.data(base + "/304-no-store")
        let (second, _) = try await HTTPClient.$cacheMode.withValue(.revalidate) {
            try await client.data(base + "/304-no-store")
        }
        let log = FakeSourceServer.log("/304-no-store")
        #expect(second == first)
        #expect(log.requests == 3)
        #expect(log.notModified == 1)
        #expect(log.bodyBytes == first.count * 2)
        #expect(log.lastHeaders["If-None-Match"] == nil)
    }

    @Test func libraryUpdateModes() {
        #expect(LibraryUpdater.cacheMode(mangaIds: nil, automatic: true, recent: .scheduled) == .normal)
        #expect(LibraryUpdater.cacheMode(mangaIds: ["a"], automatic: false, recent: nil) == .normal)
        #expect(LibraryUpdater.cacheMode(mangaIds: nil, automatic: false, recent: nil) == .revalidate)
        #expect(LibraryUpdater.cacheMode(mangaIds: nil, automatic: false, recent: .scheduled) == .revalidate)
        #expect(LibraryUpdater.cacheMode(mangaIds: nil, automatic: false, recent: .retry) == .revalidate)
        #expect(LibraryUpdater.cacheMode(mangaIds: nil, automatic: false, recent: .observed([])) == .revalidate)
    }

    @Test func imageSessionHasNoURLCache() {
        #expect(ImageDiskStore.session.configuration.urlCache == nil)
    }
}
