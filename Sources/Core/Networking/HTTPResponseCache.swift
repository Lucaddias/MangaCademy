import CryptoKit
import Foundation

/// Como o `HTTPClient` usa o cache de respostas.
public enum HTTPCacheMode: Sendable {
    /// Serve do cache dentro da janela de frescor; fora dela revalida (304) quando há validadores.
    case normal
    /// Sempre vai à rede (puxar para atualizar, atualização manual), mas ainda manda
    /// If-None-Match/If-Modified-Since: se nada mudou o servidor responde 304 sem corpo.
    case revalidate
}

/// Cache próprio das respostas HTML/JSON das fontes.
///
/// O `URLCache` não serve: esses sites costumam mandar `Cache-Control: no-store/private`
/// e ele simplesmente não guarda nada. Aqui guardamos o corpo com o ETag/Last-Modified e a hora
/// em que foi validado, para (1) não repetir a mesma requisição por alguns minutos e
/// (2) depois disso perguntar ao servidor "mudou?" e receber um 304 vazio quando não mudou.
public final class HTTPResponseCache: @unchecked Sendable {
    public static let shared = HTTPResponseCache(directory: defaultDirectory)

    struct Entry: Codable, Sendable {
        var finalURL: String
        var body: Data
        var etag: String?
        var lastModified: String?
        /// Última vez que o servidor confirmou este corpo (200 ou 304).
        var validatedAt: Date

        var hasValidators: Bool { etag != nil || lastModified != nil }
    }

    /// Páginas maiores que isso não valem o espaço (e quase nunca se repetem).
    static let maxBodyBytes = 2 * 1024 * 1024

    private let lock = NSLock()
    private var memory: [String: Entry] = [:]
    private var memoryOrder: [String] = []
    private var memoryBytes = 0
    private let memoryLimit: Int
    private let directory: URL?
    private let diskLimit: Int
    private var storesSinceTrim = 0
    let now: @Sendable () -> Date

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("http-responses-v1", isDirectory: true)
    }

    /// `directory` nil = só memória (testes).
    init(directory: URL?, memoryLimit: Int = 8 * 1024 * 1024, diskLimit: Int = 40 * 1024 * 1024, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.memoryLimit = memoryLimit
        self.diskLimit = diskLimit
        self.now = now
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// Chave: método, URL e todos os cabeçalhos pedidos (User-Agent, Referer, Accept, token…),
    /// para que variações da mesma URL nunca se misturem.
    static func key(for request: URLRequest) -> String {
        var text = "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "")"
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
            text += "\n\(name.lowercased()):\(value)"
        }
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func entry(for key: String) -> Entry? {
        if let hit = lock.withLock({ memory[key] }) { return hit }
        guard let file = fileURL(for: key),
              let data = try? Data(contentsOf: file),
              let entry = try? PropertyListDecoder().decode(Entry.self, from: data) else { return nil }
        lock.withLock { remember(entry, for: key) }
        return entry
    }

    func store(_ entry: Entry, for key: String) {
        guard entry.body.count <= Self.maxBodyBytes else { return }
        let shouldTrim: Bool = lock.withLock {
            remember(entry, for: key)
            storesSinceTrim += 1
            if storesSinceTrim >= 40 { storesSinceTrim = 0; return true }
            return false
        }
        guard let file = fileURL(for: key) else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        if let data = try? encoder.encode(entry) {
            try? data.write(to: file, options: .atomic)
        }
        if shouldTrim { trimDisk() }
    }

    /// O servidor respondeu 304: o corpo guardado continua valendo a partir de agora.
    func markValidated(_ key: String) -> Entry? {
        guard var entry = entry(for: key) else { return nil }
        entry.validatedAt = now()
        store(entry, for: key)
        return entry
    }

    public func removeAll() {
        lock.withLock {
            memory = [:]
            memoryOrder = []
            memoryBytes = 0
        }
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileURL(for key: String) -> URL? {
        directory?.appendingPathComponent(key)
    }

    /// Chamar com o lock. LRU simples por bytes.
    private func remember(_ entry: Entry, for key: String) {
        if let old = memory[key] {
            memoryBytes -= old.body.count
            memoryOrder.removeAll { $0 == key }
        }
        memory[key] = entry
        memoryOrder.append(key)
        memoryBytes += entry.body.count
        while memoryBytes > memoryLimit, memoryOrder.count > 1 {
            let evicted = memoryOrder.removeFirst()
            memoryBytes -= memory.removeValue(forKey: evicted)?.body.count ?? 0
        }
    }

    /// Apaga os arquivos mais antigos até caber no limite.
    private func trimDisk() {
        guard let directory else { return }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var items = files.compactMap { url -> (URL, Date, Int)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }
        var total = items.reduce(0) { $0 + $1.2 }
        guard total > diskLimit else { return }
        items.sort { $0.1 < $1.1 }
        for (url, _, size) in items where total > diskLimit {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }
}
