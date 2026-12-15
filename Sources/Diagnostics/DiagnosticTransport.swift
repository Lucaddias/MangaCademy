import Foundation

struct DiagnosticBatch: Codable, Sendable {
    let id: UUID
    let day: String
    let build: String
    let osMajor: Int
    let events: [DiagnosticEvent]

    init(events: [DiagnosticEvent], date: Date = .now) {
        id = UUID()
        day = date.formatted(.iso8601.year().month().day().dateSeparator(.dash))
        let release = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let revision = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        build = String("\(release).\(revision)".filter { $0.isASCII && ($0.isNumber || $0 == ".") }.prefix(32))
        osMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        self.events = events
    }
}

private final class DiagnosticRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

actor DiagnosticTransport {
    private let endpoint: URL?
    private let file: URL
    private let session: URLSession
    private var batches: [DiagnosticBatch]?
    private var generation = 0
    private var isEnabled: Bool
    private var sender: Task<Void, Never>?
    private var retryAfter: ContinuousClock.Instant?
    private var retrySeconds = 5

    init(endpoint: URL?, file: URL? = nil, enabled: Bool = UserDefaults.standard.bool(forKey: OperationalDiagnostics.preferenceKey)) {
        self.endpoint = endpoint
        isEnabled = enabled
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.file = file ?? directory.appendingPathComponent(endpoint == nil ? "OperationalDiagnostics/local.json" : "OperationalDiagnostics/upload.json")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        session = URLSession(configuration: configuration, delegate: DiagnosticRedirectPolicy(), delegateQueue: nil)
    }

    static func configuredEndpoint() -> URL? {
        #if DEBUG
        let local = ProcessInfo.processInfo.environment["MANGACADEMY_DIAGNOSTICS_ENDPOINT"]
        #else
        let local: String? = nil
        #endif
        let configured = local ?? (Bundle.main.object(forInfoDictionaryKey: "OperationalDiagnosticsEndpoint") as? String)
        guard let configured, let url = URL(string: configured), let host = url.host,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        #if DEBUG
        if url.scheme == "http", ["127.0.0.1", "localhost"].contains(host) { return url }
        #endif
        return url.scheme == "https" ? url : nil
    }

    func setEnabled(_ enabled: Bool, generation: Int) {
        guard generation > self.generation else { return }
        reset(generation)
        isEnabled = enabled
        if enabled { startSending() }
    }

    func enqueue(_ events: [DiagnosticEvent], generation: Int) {
        guard generation >= self.generation else { return }
        if generation > self.generation {
            // A primeira gravação pode chegar antes da tarefa que atualiza o consentimento.
            reset(generation)
            isEnabled = true
        }
        guard isEnabled else { return }
        load()
        if !events.isEmpty {
            batches?.append(DiagnosticBatch(events: events))
            if let count = batches?.count, count > 40 { batches?.removeFirst(count - 40) }
            persist()
        }
        startSending()
    }

    private func reset(_ generation: Int) {
        self.generation = generation
        sender?.cancel()
        sender = nil
        retryAfter = nil
        retrySeconds = 5
        batches = []
        try? FileManager.default.removeItem(at: file)
    }

    private func load() {
        guard batches == nil else { return }
        let decoded = try? JSONDecoder().decode([DiagnosticBatch].self, from: Data(contentsOf: file))
        let cutoff = Date.now.addingTimeInterval(-7 * 86_400).formatted(.iso8601.year().month().day().dateSeparator(.dash))
        batches = decoded?.filter { $0.day >= cutoff } ?? []
        if decoded?.count != batches?.count { persist() }
    }

    private func startSending() {
        guard let endpoint, sender == nil, batches?.isEmpty == false else { return }
        let generation = generation
        sender = Task { await send(to: endpoint, generation: generation) }
    }

    private func send(to endpoint: URL, generation: Int) async {
        defer { if self.generation == generation { sender = nil } }
        while isEnabled, self.generation == generation, !Task.isCancelled, let batch = batches?.first {
            if let retryAfter, retryAfter > .now {
                do { try await ContinuousClock().sleep(until: retryAfter) } catch { return }
                continue
            }
            do {
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode(batch)
                let (_, response) = try await session.data(for: request, delegate: NetworkUsageMeter.shared.delegate(for: .service))
                guard self.generation == generation, !Task.isCancelled else { return }
                guard let status = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
                guard (200..<300).contains(status) || [400, 413, 422].contains(status) else {
                    throw URLError(.badServerResponse)
                }
                batches?.removeAll { $0.id == batch.id }
                persist()
                retrySeconds = 5
                retryAfter = nil
            } catch {
                guard self.generation == generation, !Task.isCancelled else { return }
                retryAfter = .now.advanced(by: .seconds(retrySeconds))
                retrySeconds = min(retrySeconds * 2, 300)
            }
        }
    }

    private func persist() {
        guard let batches else { return }
        do {
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try folder.setResourceValues(attributes)
            try JSONEncoder().encode(batches).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // A fila continua em memória se o armazenamento estiver indisponível.
        }
    }
}
