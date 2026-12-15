// Fora do binário enquanto NEXUS_INTEGRATION não estiver definido (build do TestFlight sem sincronização nem cifra própria).
#if NEXUS_INTEGRATION
import CryptoKit
import Foundation
import Observation
import Security

/// Conexão da biblioteca consentida pelo usuário via Nexus Connection API.
@MainActor
@Observable
final class NexusConnection {
    static let shared = NexusConnection()
    nonisolated static let callbackURL = URL(string: "com.lucadias.mangacademy://nexus")!
    private static let origin = URL(string: "https://nexustoons.com")!
    private static let sessionKey = "nexus.connection.session"
    private static let queueKey = "nexus.connection.activities"

    struct Profile: Codable {
        let sub: String
        let username: String
        let displayName: String?

        var name: String { displayName?.nilIfEmpty ?? username }
    }

    struct Work: Codable, Equatable {
        let title: String
        let alternativeTitles: [String]

        init(title: String, alternativeTitles: [String] = []) {
            self.title = title
            var seen = Set([title])
            self.alternativeTitles = alternativeTitles.filter { !$0.trimmed.isEmpty && seen.insert($0).inserted }
        }

        init(_ manga: Manga) {
            self.init(title: manga.title, alternativeTitles: UnifiedWork.refs(fromJSON: manga.sourcesJSON).map(\.title))
        }
    }

    struct Authorization {
        let url: URL
        let state: String
        let verifier: String
        let clientID: String

        func code(from callback: URL) throws -> String {
            guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
                  components.scheme == NexusConnection.callbackURL.scheme,
                  components.host == NexusConnection.callbackURL.host,
                  components.path.isEmpty, components.port == nil,
                  components.user == nil, components.password == nil, components.fragment == nil else {
                throw Failure.invalidCallback
            }
            let items = components.queryItems ?? []
            let states = items.filter { $0.name == "state" }
            guard states.count == 1, states.first?.value == state else { throw Failure.invalidCallback }
            if items.contains(where: { $0.name == "error" }) { throw Failure.denied }
            let codes = items.filter { $0.name == "code" }
            guard codes.count == 1, let code = codes.first?.value?.nilIfEmpty else { throw Failure.invalidCallback }
            return code
        }
    }

    private struct Grant: Decodable {
        let accessToken: String
        let expiresIn: Int
        let scope: String
    }

    private struct Session: Codable {
        let token: String
        let expiresAt: Date
        let profile: Profile
    }

    private struct Activity: Codable, Equatable {
        let type: String
        let manga: Work
        var chapterNumber: String? = nil
        var metadata: String? = nil
    }

    private struct Queue: Codable {
        let account: String
        var activities: [Activity]
    }

    private struct ActivityReceipt: Decodable { let ok: Bool }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }

    enum Failure: LocalizedError {
        case missingClientID, invalidCallback, denied, invalidResponse, missingPermission, storage
        case http(Int)

        var errorDescription: String? {
            switch self {
            case .missingClientID: return "Informe o client ID registrado para o MangaCademy na Nexus."
            case .invalidCallback: return "A resposta de autorização da Nexus não corresponde à solicitação."
            case .denied: return "A conexão com a Nexus não foi autorizada."
            case .invalidResponse: return "A Nexus devolveu uma resposta inesperada."
            case .missingPermission: return "Autorize a sincronização de atividades na Nexus."
            case .storage: return "Não foi possível guardar a sessão da Nexus no aparelho."
            case .http(401): return "A sessão da Nexus expirou. Conecte a conta novamente."
            case .http(429): return "A Nexus limitou os envios. Aguarde e tente novamente."
            case .http(let status): return "A Nexus respondeu com erro HTTP \(status)."
            }
        }
    }

    private var session: Session?
    private var queue: Queue?
    private(set) var syncError: String?
    private(set) var isSyncing = false
    private var disconnecting = false
    private let http = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    var profile: Profile? {
        guard let session, session.expiresAt > Date() else { return nil }
        return session.profile
    }

    var queuedCount: Int { queue?.activities.count ?? 0 }

    private init() {
        let decoder = JSONDecoder()
        if let value = Keychain.get(Self.sessionKey) {
            session = try? decoder.decode(Session.self, from: Data(value.utf8))
        }
        if let data = UserDefaults.standard.data(forKey: Self.queueKey) {
            queue = try? decoder.decode(Queue.self, from: data)
        }
    }

    static func authorization(clientID: String) throws -> Authorization {
        let clientID = clientID.trimmed
        guard clientID.range(of: #"^[a-z0-9_-]{3,32}$"#, options: .regularExpression) != nil else {
            throw Failure.missingClientID
        }
        let verifier = try randomValue()
        let state = try randomValue()
        var url = URLComponents(url: origin.appending(path: "static/oauth-consent.html"), resolvingAgainstBaseURL: false)!
        url.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: callbackURL.absoluteString),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "profile activities:write"),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        return Authorization(url: url.url!, state: state, verifier: verifier, clientID: clientID)
    }

    func connect(_ authorization: Authorization, callback: URL) async throws {
        let code = try authorization.code(from: callback)
        let data = try await request("oauth/token", form: [
            "grant_type": "authorization_code",
            "client_id": authorization.clientID,
            "redirect_uri": Self.callbackURL.absoluteString,
            "code": code,
            "code_verifier": authorization.verifier,
        ])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let grant = try decoder.decode(Grant.self, from: data)
        guard grant.expiresIn > 0, !grant.accessToken.isEmpty else { throw Failure.invalidResponse }
        let scopes = grant.scope.split { $0 == "," || $0.isWhitespace }
        guard scopes.contains("profile"), scopes.contains("activities:write") else { throw Failure.missingPermission }
        let user = try await request("oauth/userinfo", bearer: grant.accessToken)
        let profile = try decoder.decode(Profile.self, from: user)
        guard !profile.sub.isEmpty else { throw Failure.invalidResponse }
        let connected = Session(token: grant.accessToken, expiresAt: Date().addingTimeInterval(Double(grant.expiresIn)), profile: profile)
        let value = String(decoding: try JSONEncoder().encode(connected), as: UTF8.self)
        Keychain.set(value, for: Self.sessionKey)
        guard Keychain.get(Self.sessionKey) == value else { throw Failure.storage }
        session = connected
        if queue?.account != profile.sub { saveQueue(nil) }
        syncError = nil
        resumeSync()
    }

    func disconnect() async throws {
        guard let session else { return }
        disconnecting = true
        defer { disconnecting = false }
        do {
            _ = try await request("oauth/revoke", form: ["token": session.token])
        } catch Failure.http(401) {
            // O token já não autentica.
        }
        Keychain.set(nil, for: Self.sessionKey)
        self.session = nil
        saveQueue(nil)
        syncError = nil
    }

    func favorite(_ favorite: Bool, works: [Work]) {
        let metadata = favorite ? #"{"favorite":true}"# : #"{"favorite":false}"#
        enqueue(works.map { Activity(type: "rated", manga: $0, metadata: metadata) })
    }

    func chaptersRead(_ numbers: [Double], work: Work) {
        let activities = Set(numbers.filter { $0.isFinite && $0 > 0 }).sorted().map { number in
            let text = String(number)
            return Activity(type: "chapter_read", manga: work, chapterNumber: text.hasSuffix(".0") ? String(text.dropLast(2)) : text)
        }
        enqueue(activities)
    }

    func resumeSync() {
        guard !isSyncing, !disconnecting, let current = session,
              profile != nil, queue?.account == current.profile.sub, queuedCount > 0 else { return }
        isSyncing = true
        syncError = nil
        Task {
            defer { isSyncing = false }
            while !disconnecting, session?.token == current.token, profile != nil, let activity = queue?.activities.first {
                do {
                    let data = try await request("api/v1/conn/sync/activity", bearer: current.token, json: JSONEncoder().encode(activity))
                    guard session?.token == current.token else { return }
                    guard try JSONDecoder().decode(ActivityReceipt.self, from: data).ok else { throw Failure.invalidResponse }
                    if var remaining = queue {
                        remaining.activities.removeFirst()
                        saveQueue(remaining.activities.isEmpty ? nil : remaining)
                    }
                    if queuedCount > 0 { try await Task.sleep(for: .milliseconds(550)) }
                } catch {
                    guard session?.token == current.token else { return }
                    if case Failure.http(401) = error {
                        Keychain.set(nil, for: Self.sessionKey)
                        session = nil
                    }
                    syncError = error.localizedDescription
                    return
                }
            }
        }
    }

    private func enqueue(_ activities: [Activity]) {
        guard !activities.isEmpty, !disconnecting, let account = session?.profile.sub,
              activities.allSatisfy({ !$0.manga.title.trimmed.isEmpty }) else { return }
        var updated = Queue(account: account, activities: [])
        if let queue, queue.account == account { updated = queue }
        updated.activities.append(contentsOf: activities)
        saveQueue(updated)
        if syncError == nil { resumeSync() }
    }

    private func saveQueue(_ value: Queue?) {
        queue = value
        UserDefaults.standard.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.queueKey)
    }

    private func request(_ path: String, bearer: String? = nil, form: [String: String]? = nil, json: Data? = nil) async throws -> Data {
        var request = URLRequest(url: Self.origin.appending(path: path), timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let form {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(form.map { "\(HTTPClient.formEncode($0.key))=\(HTTPClient.formEncode($0.value))" }.joined(separator: "&").utf8)
        } else if let json {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = json
        }
        let (data, response) = try await http.data(for: request, delegate: NetworkUsageMeter.shared.delegate(for: .service))
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw Failure.http(http.statusCode) }
        return data
    }

    private static func randomValue() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw Failure.storage }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
#endif
