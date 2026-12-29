import Foundation

/// Regras de transporte do app: só HTTPS e só hosts públicos.
///
/// O conteúdo das fontes não é confiável (HTML, JSON e links vêm de centenas de sites), então
/// nenhum endereço tirado dele pode baixar a conexão para HTTP nem apontar para a rede local.
public enum NetworkSecurity {
    /// A URL pronta para ser pedida: HTTPS fica como está, HTTP vira HTTPS. `nil` quando o
    /// esquema é outro (`file:`, `data:`...), falta o host ou ele não é público.
    public static func secured(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host, isPublicHost(host) else { return nil }
        switch scheme {
        case "https":
            return url
        case "http":
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
            components.scheme = "https"
            if components.port == 80 { components.port = nil }
            return components.url
        default:
            return nil
        }
    }

    /// Próximo passo de um redirecionamento, ou `nil` para não seguir.
    static func redirect(to request: URLRequest, from current: URL?, category: NetworkCategory) -> URLRequest? {
        // Serviços do app (conta, diagnósticos) têm endereço fixo: redirecionar levaria o token junto.
        guard category != .service, let url = request.url, let target = secured(url) else { return nil }
        // Site HTTPS que manda para a própria versão HTTP: seguir voltaria ao mesmo lugar para sempre.
        if target != url, target == current { return nil }
        var next = request
        next.url = target
        return next
    }

    /// Falso para loopback, rede local, link-local e nomes sem domínio público.
    /// Não resolve DNS: um domínio público que aponte para um IP privado passa.
    public static func isPublicHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }
        // Endereço IPv6 com zona (`fe80::1%en0`).
        let address = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host

        if address.contains(":") {
            var parsed = in6_addr()
            guard inet_pton(AF_INET6, address, &parsed) == 1 else { return false }
            return isPublic(ipv6: withUnsafeBytes(of: &parsed) { Array($0) })
        }
        // `inet_aton` aceita as mesmas formas que o sistema usaria para conectar:
        // "127.1", "0x7f000001" e "2130706433" são todas 127.0.0.1.
        var parsed = in_addr()
        if inet_aton(address, &parsed) != 0 {
            return isPublic(ipv4: withUnsafeBytes(of: &parsed) { Array($0) })
        }
        guard host.contains(".") else { return false }
        let localSuffixes = [".localhost", ".local", ".internal", ".intranet", ".lan", ".home", ".home.arpa"]
        return !localSuffixes.contains(where: host.hasSuffix)
    }

    private static func isPublic(ipv4 b: [UInt8]) -> Bool {
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168), (198, 18...19): return false
        case (172, 16...31), (100, 64...127): return false
        case (224..., _): return false
        default: return true
        }
    }

    private static func isPublic(ipv6 b: [UInt8]) -> Bool {
        let prefix = b[0..<12]
        // ::, ::1 e IPv4 embutido (`::ffff:a.b.c.d`, `::a.b.c.d`, NAT64 `64:ff9b::a.b.c.d`).
        let mapped = prefix.prefix(10).allSatisfy { $0 == 0 } && (b[10] == 0xFF && b[11] == 0xFF || b[10] == 0 && b[11] == 0)
        let nat64 = Array(prefix) == [0x00, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0]
        if mapped || nat64 { return isPublic(ipv4: Array(b[12...])) }
        if b[0] & 0xFE == 0xFC { return false } // fc00::/7
        if b[0] == 0xFE { return false }        // fe80::/10 e fec0::/10
        return b[0] != 0xFF                     // multicast
    }

    /// URL base para uma fonte: HTTPS, host público, sem usuário/senha, query ou fragmento.
    /// Devolve sem a barra final, como o catálogo.
    public static func normalizedBaseUrl(_ raw: String) -> String? {
        let text = raw.trimmed
        guard let components = URLComponents(string: text), components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              let host = components.host, isPublicHost(host) else { return nil }
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }
}

/// Promove para HTTPS os pedidos HTTP de uma `URLSession` e recusa hosts locais.
///
/// Serve às imagens: muitas fontes (e capas já salvas na biblioteca) ainda trazem URLs `http://`,
/// que o ATS recusaria. A URL pedida continua sendo a chave do cache em disco.
final class InsecureRequestUpgrader: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return false }
        return scheme == "http" || NetworkSecurity.secured(url) == nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let secure = NetworkSecurity.secured(url),
              let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": secure.absoluteString]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.appTransportSecurityRequiresSecureConnection))
            return
        }
        var next = request
        next.url = secure
        client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
    }

    override func stopLoading() {}
}
