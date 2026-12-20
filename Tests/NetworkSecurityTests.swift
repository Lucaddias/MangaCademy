import Foundation
import Testing
@testable import MihonReader

/// Responde por host+caminho, sem rede, e guarda o que foi pedido.
private final class FakeSite: URLProtocol {
    nonisolated(unsafe) static var requested: [URL] = []
    nonisolated(unsafe) static var redirects: [String: String] = [:]
    static let lock = NSLock()

    static func reset(redirects: [String: String] = [:]) {
        lock.withLock { requested = []; self.redirects = redirects }
    }
    static var urls: [String] { lock.withLock { requested.map(\.absoluteString) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let target = Self.lock.withLock { () -> String? in
            Self.requested.append(url)
            return Self.redirects[url.absoluteString]
        }
        if let target {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("ok".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
struct NetworkSecurityTests {
    @Test(arguments: [
        "localhost", "app.localhost", "impressora.local", "router", "127.0.0.1", "127.1", "2130706433", "0x7f000001",
        "0.0.0.0", "10.0.0.1", "172.16.0.1", "172.31.255.255", "192.168.0.1", "169.254.169.254", "100.64.0.1", "224.0.0.1",
        "255.255.255.255", "::1", "[::1]", "::", "fe80::1", "fe80::1%en0", "fc00::1", "fd12::1", "ff02::1",
        "::ffff:127.0.0.1", "::ffff:192.168.0.1", "64:ff9b::10.0.0.1", "localhost.", "",
    ])
    func rejectsLocalHosts(_ host: String) {
        #expect(!NetworkSecurity.isPublicHost(host))
    }

    @Test(arguments: ["mangadex.org", "a.b.example.com", "8.8.8.8", "172.32.0.1", "172.15.0.1", "100.128.0.1", "2606:4700::1111", "::ffff:8.8.8.8", "10.com"])
    func acceptsPublicHosts(_ host: String) {
        #expect(NetworkSecurity.isPublicHost(host))
    }

    @Test func upgradesHTTPAndRefusesOtherSchemes() {
        func secured(_ text: String) -> String? { URL(string: text).flatMap(NetworkSecurity.secured)?.absoluteString }
        #expect(secured("http://a.com:80/x%2Fy?q=%20#f") == "https://a.com/x%2Fy?q=%20#f")
        #expect(secured("https://a.com/x") == "https://a.com/x")
        for text in ["file:///etc/passwd", "ftp://a.com", "data:text/html,x", "https://10.0.0.1/", "http://localhost/", "/relativo"] {
            #expect(secured(text) == nil, "\(text)")
        }
    }

    @Test func everyBundledSourceIsHTTPSAndPublic() {
        // A fonte personalizável não tem endereço: só funciona depois que o usuário informa um.
        for source in SourceCatalogLoader.loadBundled().sources where source.requiresBaseUrlOverride != true {
            for url in [source.baseUrl] + (source.mirrors ?? []) {
                #expect(NetworkSecurity.normalizedBaseUrl(url) != nil, "\(source.id): \(url)")
            }
        }
    }

    @Test func infoPlistKeepsTransportSecurityAndPrivateDocuments() {
        let info = Bundle.main.infoDictionary ?? [:]
        let transport = info["NSAppTransportSecurity"] as? [String: Any]
        #expect(transport?["NSAllowsArbitraryLoads"] as? Bool != true)
        #expect(info["UIFileSharingEnabled"] as? Bool != true)
        #expect(info["LSSupportsOpeningDocumentsInPlace"] as? Bool != true)
    }

    @Test func clientUpgradesAndNeverReachesLocalHosts() async throws {
        FakeSite.reset()
        let client = HTTPClient(protocolClasses: [FakeSite.self])
        _ = try await client.data("http://site.example/a")
        #expect(FakeSite.urls == ["https://site.example/a"])
        for url in ["https://192.168.0.1/", "http://localhost:8080/", "file:///etc/passwd"] {
            await #expect(throws: HTTPError.self) { _ = try await client.data(url) }
        }
        #expect(FakeSite.urls.count == 1)
    }

    @Test func redirectsStayOnHTTPS() async throws {
        FakeSite.reset(redirects: [
            "https://site.example/a": "http://novo.example/b",
            "https://site.example/rede": "http://192.168.0.1/",
            "https://site.example/ciclo": "http://site.example/ciclo",
        ])
        let client = HTTPClient(protocolClasses: [FakeSite.self])
        let (_, final) = try await client.data("https://site.example/a")
        #expect(final.absoluteString == "https://novo.example/b")
        await #expect(throws: HTTPError.badStatus(302)) { _ = try await client.data("https://site.example/rede") }
        await #expect(throws: HTTPError.badStatus(302)) { _ = try await client.data("https://site.example/ciclo") }
        #expect(!FakeSite.urls.contains { $0.hasPrefix("http://") })
    }

    /// O delegate da tarefa (medidor) passa por cima do `NoRedirects` da sessão da conta.
    @Test func serviceRequestsNeverFollowRedirects() async throws {
        FakeSite.reset(redirects: ["https://conta.example/token": "https://outro.example/"])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeSite.self]
        let request = URLRequest(url: URL(string: "https://conta.example/token")!)
        let (_, response) = try await URLSession(configuration: config)
            .data(for: request, delegate: NetworkUsageMeter.shared.delegate(for: .service))
        #expect((response as? HTTPURLResponse)?.statusCode == 302)
        #expect(FakeSite.urls == ["https://conta.example/token"])
    }

    @Test func imageSessionUpgradesHTTPAndRefusesLocalHosts() async throws {
        FakeSite.reset()
        let session = ImageDiskStore.makeSession(protocols: [InsecureRequestUpgrader.self, FakeSite.self])
        let delegate = NetworkUsageMeter.shared.delegate(for: .cover)
        var request = URLRequest(url: URL(string: "http://img.example/capa.jpg")!)
        request.setValue("https://site.example/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request, delegate: delegate)
        #expect(data == Data("ok".utf8))
        #expect(response.url?.absoluteString == "https://img.example/capa.jpg")
        #expect(FakeSite.urls == ["https://img.example/capa.jpg"])
        for url in ["https://192.168.0.1/a.jpg", "http://127.0.0.1/a.jpg"] {
            await #expect(throws: URLError.self) { _ = try await session.data(for: URLRequest(url: URL(string: url)!), delegate: delegate) }
        }
        #expect(FakeSite.urls.count == 1)
    }

    // MARK: - Domínio alternativo

    private func router(_ defaults: UserDefaults) -> SourceRouter {
        SourceRouter(definitions: [
            SourceDefinition(id: "a", name: "A", lang: "pt-BR", baseUrl: "https://www.fonte-a.com", tier: .theme,
                             contentWarning: "SAFE", engine: SourceEngineConfig(type: "madara"), mirrors: ["https://espelho.net"]),
        ], defaults: defaults)
    }

    @Test func overrideAcceptsOnlyCatalogHostsOrAConfirmedOne() {
        let defaults = UserDefaults(suiteName: "override-\(UUID().uuidString)")!
        let router = router(defaults)
        #expect(router.evaluateBaseUrlOverride("https://espelho.net/") == .accepted)
        #expect(router.evaluateBaseUrlOverride("https://novo.fonte-a.com") == .accepted)
        #expect(router.evaluateBaseUrlOverride("https://malfonte-a.com") == .needsConfirmation(host: "malfonte-a.com"))
        for url in ["http://espelho.net", "https://127.0.0.1", "https://192.168.1.1:8443", "https://user:senha@espelho.net", "espelho.net", "https://espelho.net?x=1"] {
            #expect(router.evaluateBaseUrlOverride(url) == .rejected, "\(url)")
            #expect(!router.setBaseUrlOverride(url, for: "a", confirmedHost: URL(string: url)?.host))
        }
        #expect(!router.setBaseUrlOverride("https://novo.com", for: "a"))
        #expect(!router.setBaseUrlOverride("https://novo.com", for: "a", confirmedHost: "outro.com"))
        #expect(router.domainOverrides.isEmpty)
        #expect(router.setBaseUrlOverride("https://novo.com/", for: "a", confirmedHost: "novo.com"))
        #expect(router.activeBaseUrl(for: "a") == "https://novo.com")
    }

    @Test func savedInsecureOverridesAreUpgradedOrDropped() {
        let defaults = UserDefaults(suiteName: "override-\(UUID().uuidString)")!
        let key = "source_router_domain_overrides_v1"
        defaults.set(["a": "http://antigo.com", "b": "http://192.168.0.1", "c": "https://ok.com"], forKey: key)
        let router = router(defaults)
        #expect(router.domainOverrides == ["a": "https://antigo.com", "c": "https://ok.com"])
        #expect(defaults.dictionary(forKey: key) as? [String: String] == router.domainOverrides)
    }

    // MARK: - WebView

    @Test func webViewLeavesOnlyHTTPSPages() {
        func decide(_ text: String, main: Bool = true) -> WebNavigationPolicy { .decide(URL(string: text), mainFrame: main) }
        #expect(decide("https://site.com/") == .allow)
        #expect(decide("http://site.com/a") == .upgrade(URL(string: "https://site.com/a")!))
        #expect(decide("http://site.com/a", main: false) == .cancel)
        #expect(decide("about:blank") == .allow)
        #expect(decide("blob:https://challenges.cloudflare.com/1", main: false) == .allow)
        for url in ["file:///etc/passwd", "data:text/html,x", "tel:190", "mangacademy://ajustes", "itms-apps://x", "https://192.168.0.1/", "blob:https://a.com/1"] {
            #expect(decide(url) == .cancel, "\(url)")
        }
    }

    @Test func cookiesBelongOnlyToTheSourceSite() {
        let hosts: Set = ["www.fonte.com"]
        for domain in ["www.fonte.com", ".fonte.com", "fonte.com", "api.fonte.com"] {
            #expect(SourceWebSession.belongs(domain, to: hosts), "\(domain)")
        }
        for domain in [".outra.com", "malfonte.com", ".com", "com", "fonte.com.br", ""] {
            #expect(!SourceWebSession.belongs(domain, to: hosts), "\(domain)")
        }
    }

    @MainActor
    @Test func webSessionIsIsolatedAndCopiesOnlyItsCookies() async throws {
        func cookie(_ domain: String, _ name: String) -> HTTPCookie {
            HTTPCookie(properties: [.domain: domain, .path: "/", .name: name, .value: "1", .secure: "TRUE"])!
        }
        let first = SourceWebSession(url: URL(string: "https://www.fonte.com")!)
        let second = SourceWebSession(url: URL(string: "https://outra.com")!)
        #expect(!first.store.isPersistent)
        await first.store.httpCookieStore.setCookie(cookie(".fonte.com", "cf_clearance"))
        await first.store.httpCookieStore.setCookie(cookie(".anuncio.net", "rastreio"))
        #expect(await first.cookiesForApp().map(\.name) == ["cf_clearance"])
        #expect(await second.store.httpCookieStore.allCookies().isEmpty)
        first.trustRedirect(to: URL(string: "http://anuncio.net"))
        #expect(await first.cookiesForApp().count == 1)
        first.trustRedirect(to: URL(string: "https://anuncio.net"))
        #expect(await first.cookiesForApp().count == 2)
    }
}
