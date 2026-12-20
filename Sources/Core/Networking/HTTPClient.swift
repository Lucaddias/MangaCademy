import Foundation

public enum HTTPError: LocalizedError, Equatable, Sendable {
    case badURL(String)
    case badStatus(Int)
    case blocked
    case parse(String)
    /// Endereço fora das regras de `NetworkSecurity` (esquema ou host).
    case insecure(String)

    public var errorDescription: String? {
        switch self {
        case .badURL(let url): return "URL inválida: \(url)"
        case .badStatus(let code): return "O site respondeu com erro HTTP \(code)"
        case .blocked: return "O site bloqueou o acesso (proteção anti-bot/Cloudflare)"
        case .parse(let what): return "Não foi possível ler \(what)"
        case .insecure(let host): return "Endereço recusado por segurança: \(host)"
        }
    }
}

/// Cliente HTTP compartilhado pelos motores de fonte.
public final class HTTPClient {
    public static let shared = HTTPClient()

    public static let browserUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// Troca o User-Agent das requisições que não passam um próprio (ferramentas de linha de comando).
    /// No app fica sempre `nil`.
    public static var userAgentOverride: String?

    /// Modo de cache da tarefa atual. Puxar para atualizar e a atualização manual rodam com
    /// `.revalidate` (`HTTPClient.$cacheMode.withValue(.revalidate) { ... }`); tarefas filhas herdam.
    @TaskLocal public static var cacheMode: HTTPCacheMode = .normal

    /// Por quanto tempo uma resposta GET é servida do cache sem perguntar ao servidor.
    /// Catálogo/detalhes/capítulos mudam devagar; reabrir a obra ou a atualização logo depois
    /// não precisam baixar tudo de novo. Serviços do app nunca usam a janela.
    static func freshness(for category: NetworkCategory) -> TimeInterval {
        switch category {
        case .catalog: return 10 * 60
        case .cover, .page, .download, .service: return 0
        }
    }

    private let session: URLSession
    private let cookieStorage: HTTPCookieStorage?
    private let responseCache: HTTPResponseCache

    public convenience init() {
        let config = URLSessionConfiguration.default
        // URLCache só do HTTPClient (não compartilhado com as imagens), para respostas
        // que o próprio servidor declara cacheáveis. O resto fica no HTTPResponseCache.
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("http-urlcache", isDirectory: true)
        config.urlCache = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 24 * 1024 * 1024, directory: directory)
        self.init(configuration: config, responseCache: .shared)
    }

    public convenience init(configuration: URLSessionConfiguration) {
        self.init(configuration: configuration, responseCache: HTTPResponseCache(directory: nil))
    }

    convenience init(protocolClasses: [AnyClass]) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = protocolClasses + (config.protocolClasses ?? [])
        self.init(configuration: config)
    }

    init(configuration config: URLSessionConfiguration, responseCache: HTTPResponseCache) {
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 40
        config.httpMaximumConnectionsPerHost = 4
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        // Accept-Encoding (gzip, deflate, br) é posto e decodificado pelo próprio URLSession.
        session = URLSession(configuration: config)
        cookieStorage = config.httpCookieStorage
        self.responseCache = responseCache
    }

    /// Esquece todas as respostas guardadas (URLCache próprio + cache de validadores).
    public func clearCache() {
        session.configuration.urlCache?.removeAllCachedResponses()
        responseCache.removeAll()
    }

    public func data(
        _ urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        userAgent: String = HTTPClient.userAgentOverride ?? HTTPClient.browserUserAgent,
        category: NetworkCategory = .catalog
    ) async throws -> (Data, URL) {
        guard let requested = URL(string: urlString) else { throw HTTPError.badURL(urlString) }
        guard let url = NetworkSecurity.secured(requested) else {
            throw HTTPError.insecure(requested.host ?? requested.scheme ?? urlString)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("pt-BR,pt;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        for (key, value) in headers {
            req.setValue(value, forHTTPHeaderField: key)
        }

        let window = Self.freshness(for: category)
        let mode = Self.cacheMode
        let credentialed = Self.isCredentialed(req, url: url, storage: cookieStorage)
        let conditional = req.value(forHTTPHeaderField: "If-None-Match") != nil ||
            req.value(forHTTPHeaderField: "If-Modified-Since") != nil
        let requestPolicy = CacheDirectives(req.value(forHTTPHeaderField: "Cache-Control"))
        let cacheable = window > 0 && method.uppercased() == "GET" && body == nil
            && !credentialed && !conditional && !requestPolicy.contains("no-store")
        let representationRequest = req
        let cacheKey = cacheable ? HTTPResponseCache.key(for: representationRequest) : nil
        let cached = cacheKey.flatMap { responseCache.entry(for: $0) }
        let mustRevalidate = mode == .revalidate || requestPolicy.contains("no-cache")
            || requestPolicy.maxAge != nil || req.value(forHTTPHeaderField: "Pragma")?.lowercased() == "no-cache"
        if let cached, !mustRevalidate, responseCache.now() < cached.freshUntil {
            var hit = NetworkUsageTotals()
            hit.cacheHits = 1
            NetworkUsageMeter.shared.record(hit, category: category, host: url.host)
            return (cached.body, URL(string: cached.finalURL) ?? url)
        }
        if let cached, cached.hasValidators {
            if let etag = cached.etag { req.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let lastModified = cached.lastModified { req.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        }
        if cached != nil || mustRevalidate || credentialed || requestPolicy.contains("no-store") {
            req.cachePolicy = .reloadIgnoringLocalCacheData
        }

        let delegate = NetworkUsageMeter.shared.delegate(for: category)
        var (data, response) = try await session.data(for: req, delegate: delegate)
        if let http = response as? HTTPURLResponse, http.statusCode == 304, let cacheKey,
           let cached, cached.hasValidators {
            if let policy = Self.responsePolicy(http, for: representationRequest, url: url, previous: cached) {
                var refreshed = cached
                refreshed.etag = http.value(forHTTPHeaderField: "ETag") ?? cached.etag
                refreshed.lastModified = http.value(forHTTPHeaderField: "Last-Modified") ?? cached.lastModified
                refreshed.cacheControl = policy.control
                refreshed.expires = policy.expires
                refreshed.freshUntil = policy.freshUntil(response: http, now: responseCache.now(), cap: window)
                responseCache.revalidate(refreshed, for: cacheKey, matching: cached)
                return (refreshed.body, URL(string: refreshed.finalURL) ?? url)
            }
            // O servidor retirou a permissão de reaproveitar a resposta.
            responseCache.revalidate(nil, for: cacheKey, matching: cached)
            req.setValue(nil, forHTTPHeaderField: "If-None-Match")
            req.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
            (data, response) = try await session.data(for: req, delegate: delegate)
        }
        let finalURL = response.url ?? url
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if let cacheKey, [401, 403, 404, 410].contains(http.statusCode) {
                responseCache.remove(cacheKey)
            }
            if http.statusCode == 403 || http.statusCode == 503 {
                if http.value(forHTTPHeaderField: "cf-mitigated")?.localizedCaseInsensitiveContains("challenge") == true {
                    throw HTTPError.blocked
                }
                if Self.looksLikeChallenge(data) {
                    throw HTTPError.blocked
                }
            }
            throw HTTPError.badStatus(http.statusCode)
        }
        if let cacheKey, let http = response as? HTTPURLResponse {
            if http.statusCode == 200, !data.isEmpty, !Self.looksLikeChallenge(data),
               let policy = Self.responsePolicy(http, for: representationRequest, url: url) {
                responseCache.store(HTTPResponseCache.Entry(
                    finalURL: finalURL.absoluteString,
                    body: data,
                    etag: http.value(forHTTPHeaderField: "ETag"),
                    lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
                    cacheControl: policy.control,
                    expires: policy.expires,
                    freshUntil: policy.freshUntil(response: http, now: responseCache.now(), cap: window)
                ), for: cacheKey)
            } else {
                responseCache.remove(cacheKey)
            }
        }
        return (data, finalURL)
    }

    private static func isCredentialed(_ request: URLRequest, url: URL, storage: HTTPCookieStorage?) -> Bool {
        let headers = ["Authorization", "Proxy-Authorization", "Cookie", "X-API-Key", "X-Auth-Token"]
        return url.user != nil || url.password != nil
            || headers.contains { request.value(forHTTPHeaderField: $0) != nil }
            || storage?.cookies(for: url)?.isEmpty == false
    }

    private static func responsePolicy(
        _ response: HTTPURLResponse, for request: URLRequest, url: URL, previous: HTTPResponseCache.Entry? = nil
    ) -> CacheDirectives? {
        let policy = CacheDirectives(
            response.value(forHTTPHeaderField: "Cache-Control") ?? previous?.cacheControl,
            expires: response.value(forHTTPHeaderField: "Expires") ?? previous?.expires
        )
        let varying = response.value(forHTTPHeaderField: "Vary")?.lowercased().split(separator: ",").map(\.trimmed) ?? []
        // Accept-Encoding é negociado pela mesma sessão. Os demais valores precisam
        // estar na chave ou ser cabeçalhos de seleção cujo valor ausente é conhecido.
        let knownHeaders: Set = ["accept", "accept-encoding", "accept-language", "referer", "user-agent"]
        guard response.url == url, !policy.contains("no-store"), !policy.contains("private"),
              response.value(forHTTPHeaderField: "Set-Cookie") == nil,
              response.value(forHTTPHeaderField: "cf-mitigated") == nil,
              varying.allSatisfy({ $0 != "*" && (knownHeaders.contains($0) || request.value(forHTTPHeaderField: $0) != nil) })
        else { return nil }
        return policy
    }

    private struct CacheDirectives {
        let control: String?
        let expires: String?
        private let directives: [(name: String, value: String?)]

        init(_ control: String?, expires: String? = nil) {
            self.control = control
            self.expires = expires
            directives = control?.split(separator: ",").map { part in
                let fields = part.split(separator: "=", maxSplits: 1)
                return (fields.first?.trimmed.lowercased() ?? "", fields.dropFirst().first?.trimmed)
            } ?? []
        }

        func contains(_ name: String) -> Bool {
            directives.contains { $0.name == name }
        }

        var maxAge: TimeInterval? {
            let matches = directives.filter { $0.name == "max-age" }
            guard let first = matches.first else { return nil }
            guard matches.count == 1, let token = first.value?.trimmingCharacters(in: CharacterSet(charactersIn: "\"")),
                  let seconds = UInt64(token) else { return 0 }
            return TimeInterval(seconds)
        }

        func freshUntil(response: HTTPURLResponse, now: Date, cap: TimeInterval) -> Date {
            if contains("no-cache") || response.value(forHTTPHeaderField: "Pragma")?.lowercased() == "no-cache" {
                return now
            }
            let originDate = response.value(forHTTPHeaderField: "Date").flatMap(Self.httpDate.date(from:))
            let rawAge = response.value(forHTTPHeaderField: "Age")
            let age = rawAge.flatMap { UInt64($0.trimmed) }.map { TimeInterval($0) } ?? 0
            let currentAge = max(age, originDate.map { now.timeIntervalSince($0) } ?? 0)
            let lifetime = maxAge ?? expires.map { value in
                Self.httpDate.date(from: value)?.timeIntervalSince(originDate ?? now) ?? 0
            } ?? cap
            return now.addingTimeInterval(max(0, min(cap, lifetime - currentAge)))
        }

        private static let httpDate: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
            return formatter
        }()
    }

    /// Página de desafio do Cloudflare (às vezes vem até com 200): nunca vai para o cache.
    static func looksLikeChallenge(_ data: Data) -> Bool {
        guard let text = String(data: data.prefix(4096), encoding: .utf8) else { return false }
        return text.contains("cf-chl") || text.contains("Just a moment") || text.contains("challenge-platform")
    }

    public func html(_ urlString: String, headers: [String: String] = [:]) async throws -> HTMLDocument {
        let (data, finalURL) = try await data(urlString, headers: headers)
        guard let doc = HTMLDocument(data: data, url: finalURL) else { throw HTTPError.parse("a página") }
        return doc
    }

    public func json(_ urlString: String, headers: [String: String] = [:], userAgent: String = HTTPClient.browserUserAgent) async throws -> Any {
        var allHeaders = headers
        allHeaders["Accept"] = allHeaders["Accept"] ?? "application/json, text/plain, */*"
        let (data, _) = try await data(urlString, headers: allHeaders, userAgent: userAgent)
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            throw HTTPError.parse("a resposta JSON")
        }
    }

    public func postForm(_ urlString: String, fields: [(String, String)], headers: [String: String] = [:]) async throws -> (Data, URL) {
        var allHeaders = headers
        allHeaders["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
        let body = fields
            .map { "\(Self.formEncode($0.0))=\(Self.formEncode($0.1))" }
            .joined(separator: "&")
        return try await data(urlString, method: "POST", headers: allHeaders, body: Data(body.utf8))
    }

    public func postFormHTML(_ urlString: String, fields: [(String, String)], headers: [String: String] = [:]) async throws -> HTMLDocument {
        let (data, finalURL) = try await postForm(urlString, fields: fields, headers: headers)
        guard let doc = HTMLDocument(data: data, url: finalURL) else { throw HTTPError.parse("a página") }
        return doc
    }

    private static let formAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    public static func formEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? value
    }

    public static func queryEncode(_ value: String) -> String {
        formEncode(value)
    }
}

// MARK: - JSON helpers

public extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? {
        if let s = self[key] as? String { return s }
        if let n = self[key] as? NSNumber { return n.stringValue }
        return nil
    }

    func int(_ key: String) -> Int? {
        if let n = self[key] as? NSNumber { return n.intValue }
        if let s = self[key] as? String { return Int(s) }
        return nil
    }

    func dict(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func array(_ key: String) -> [[String: Any]] { self[key] as? [[String: Any]] ?? [] }
}

// MARK: - Shared parsing helpers

public enum ChapterNumberParser {
    private static let keywordRegex = try! NSRegularExpression(
        pattern: #"(?:cap[íi]tulo|cap\.?|chapter|ch\.?|chap\.?|ep[ií]s[oó]dio|episode|ep\.?|#)\s*(\d+(?:[.,]\d+)?)"#,
        options: [.caseInsensitive]
    )
    private static let numberRegex = try! NSRegularExpression(pattern: #"(\d+(?:[.,]\d+)?)"#)

    /// Extrai o número do capítulo do nome ("Capítulo 64", "Vol. 2 Ch. 10.5"...). Retorna -1 se não houver.
    public static func parse(_ name: String) -> Double {
        let range = NSRange(name.startIndex..., in: name)
        if let m = keywordRegex.firstMatch(in: name, range: range), let r = Range(m.range(at: 1), in: name) {
            return Double(name[r].replacingOccurrences(of: ",", with: ".")) ?? -1
        }
        // Sem palavra-chave: ignora o volume e usa o último número
        let matches = numberRegex.matches(in: name, range: range)
        if let m = matches.last, let r = Range(m.range(at: 1), in: name) {
            return Double(name[r].replacingOccurrences(of: ",", with: ".")) ?? -1
        }
        return -1
    }
}

public enum DateParsing {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    /// Datas ISO-8601 com ou sem frações de segundo (até microssegundos, como "…23.466336+01:00").
    public static func iso(_ value: String) -> Date? {
        if let date = withFraction.date(from: value) ?? plain.date(from: value) { return date }
        let trimmed = value.replacingOccurrences(of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
        return trimmed == value ? nil : withFraction.date(from: trimmed)
    }
}

public enum StatusParser {
    /// 0: Desconhecido, 1: Em lançamento, 2: Completo, 3: Cancelado, 4: Hiato
    public static func parse(_ text: String?) -> Int {
        guard let t = text?.lowercased(), !t.isEmpty else { return 0 }
        let completed = ["completed", "completo", "completado", "concluído", "concluido", "finalizado", "finished", "terminé", "complété", "concluso", "completato", "مكتملة", "zakończone"]
        let ongoing = ["ongoing", "on going", "em lançamento", "em andamento", "lançando", "ativo", "updating", "publishing", "en curso", "en cours", "em postagem", "in corso", "publicándose", "publicandose", "مستمرة"]
        let hiatus = ["hiatus", "on hold", "pausado", "hiato", "en pause"]
        let cancelled = ["cancelled", "canceled", "cancelado", "dropped", "abandonado", "dropado"]
        if completed.contains(where: t.contains) { return 2 }
        if ongoing.contains(where: t.contains) { return 1 }
        if hiatus.contains(where: t.contains) { return 4 }
        if cancelled.contains(where: t.contains) { return 3 }
        return 0
    }
}

extension String {
    /// Caminho + query de uma URL absoluta (para guardar referências independentes do domínio).
    var urlPath: String {
        guard let comps = URLComponents(string: self) else { return self }
        var path = comps.percentEncodedPath
        if path.isEmpty { path = "/" }
        if let q = comps.percentEncodedQuery, !q.isEmpty { path += "?\(q)" }
        return path
    }

    var nilIfEmpty: String? {
        let t = trimmed
        return t.isEmpty ? nil : t
    }
}

extension StringProtocol {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
