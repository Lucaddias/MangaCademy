import Foundation
import WebKit

/// Navegação de uma fonte na WebView, isolada das outras: os dados ficam só em memória e, no fim,
/// voltam para o app apenas os cookies do site da fonte.
@MainActor
final class SourceWebSession {
    /// Cookies e dados desta navegação. O que precisa durar fica no `HTTPCookieStorage` do app e
    /// entra de novo na próxima abertura (só o que pertence à URL da fonte).
    private(set) lazy var store = WKWebsiteDataStore.nonPersistent()
    private(set) var trustedHosts: Set<String>

    init(url: URL) {
        trustedHosts = Set([url.host?.lowercased()].compactMap { $0 })
    }

    /// O site da fonte mudou de endereço e redirecionou sozinho, antes de qualquer toque.
    func trustRedirect(to url: URL?) {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return }
        trustedHosts.insert(host)
    }

    func cookiesForApp() async -> [HTTPCookie] {
        await store.httpCookieStore.allCookies().filter { Self.belongs($0.domain, to: trustedHosts) }
    }

    func copyCookiesToApp(_ storage: HTTPCookieStorage = .shared) async {
        for cookie in await cookiesForApp() { storage.setCookie(cookie) }
    }

    /// O cookie é do site: do host, de um domínio acima dele (`.site.com`) ou de um subdomínio.
    nonisolated static func belongs(_ cookieDomain: String, to hosts: Set<String>) -> Bool {
        var domain = cookieDomain.lowercased()
        if domain.hasPrefix(".") { domain.removeFirst() }
        guard domain.contains(".") else { return false }
        return hosts.contains { host in
            let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            return host == domain || host.hasSuffix("." + domain) || domain.hasSuffix("." + site)
        }
    }

    /// Apaga uma única vez o que versões antigas guardaram no armazenamento comum a todas as fontes.
    static func purgeLegacyStoreOnce(defaults: UserDefaults = .standard) async {
        let key = "webview_shared_store_purged"
        guard !defaults.bool(forKey: key) else { return }
        // Iniciar o WebKit é caro: espera a abertura do app terminar.
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        defaults.set(true, forKey: key)
    }
}

/// Para onde a WebView pode ir.
enum WebNavigationPolicy: Equatable {
    case allow
    case cancel
    /// Link HTTP: abre a mesma página em HTTPS.
    case upgrade(URL)

    static func decide(_ url: URL?, mainFrame: Bool) -> WebNavigationPolicy {
        guard let url, let scheme = url.scheme?.lowercased() else { return .cancel }
        switch scheme {
        case "about":
            return .allow
        case "blob":
            // Quadros de verificação (Cloudflare) usam blob; a página inteira, nunca.
            return mainFrame ? .cancel : .allow
        case "https":
            return NetworkSecurity.secured(url) == nil ? .cancel : .allow
        case "http":
            guard mainFrame, let secure = NetworkSecurity.secured(url) else { return .cancel }
            return .upgrade(secure)
        default:
            return .cancel
        }
    }
}
