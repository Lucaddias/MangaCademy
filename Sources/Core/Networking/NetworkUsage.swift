import Foundation

/// Para que serviu cada requisição: separa o consumo de dados por função do app.
public enum NetworkCategory: String, CaseIterable, Sendable, Codable {
    /// HTML/JSON das fontes: listas, busca, detalhes, capítulos, páginas de capítulo.
    case catalog
    /// Capas e outras imagens soltas (grade, detalhe, impressão digital).
    case cover
    /// Páginas do leitor, inclusive o pré-carregamento.
    case page
    /// Capítulos baixados para ler sem internet.
    case download
    /// Serviços do próprio app (conta do catálogo, diagnósticos).
    case service
}

/// Bytes trafegados (cabeçalhos + corpo, como vieram pela rede, já comprimidos).
public struct NetworkUsageTotals: Sendable, Equatable, Codable {
    /// Requisições que foram à rede.
    public var requests = 0
    /// Respostas servidas pelo cache HTTP local, sem ir à rede.
    public var cacheHits = 0
    public var sent: Int64 = 0
    public var received: Int64 = 0

    public init() {}

    public var total: Int64 { sent + received }

    public static func + (lhs: Self, rhs: Self) -> Self {
        var result = lhs
        result.requests += rhs.requests
        result.cacheHits += rhs.cacheHits
        result.sent += rhs.sent
        result.received += rhs.received
        return result
    }
}

/// Mede o tráfego de rede do app inteiro, por categoria e por domínio.
///
/// As contas vêm de `URLSessionTaskMetrics` (bytes reais na rede, depois da compressão).
/// Cada chamada de rede passa `NetworkUsageMeter.shared.delegate(for:)` como delegate da tarefa.
public final class NetworkUsageMeter: @unchecked Sendable {
    public static let shared = NetworkUsageMeter()

    private let lock = NSLock()
    private var byCategory: [NetworkCategory: NetworkUsageTotals] = [:]
    private var byHost: [String: NetworkUsageTotals] = [:]
    private var delegates: [NetworkCategory: NetworkUsageTaskDelegate] = [:]

    public init() {}

    /// Delegate de tarefa que registra os bytes na categoria indicada.
    public func delegate(for category: NetworkCategory) -> URLSessionTaskDelegate {
        lock.withLock {
            if let existing = delegates[category] { return existing }
            let created = NetworkUsageTaskDelegate(category: category, meter: self)
            delegates[category] = created
            return created
        }
    }

    public func record(_ metrics: URLSessionTaskMetrics, category: NetworkCategory, host: String?) {
        var totals = NetworkUsageTotals()
        for transaction in metrics.transactionMetrics {
            switch transaction.resourceFetchType {
            case .localCache:
                totals.cacheHits += 1
            case .networkLoad, .serverPush:
                totals.requests += 1
                totals.sent += transaction.countOfRequestHeaderBytesSent + transaction.countOfRequestBodyBytesSent
                totals.received += transaction.countOfResponseHeaderBytesReceived + transaction.countOfResponseBodyBytesReceived
            default:
                continue
            }
        }
        record(totals, category: category, host: host)
    }

    public func record(_ totals: NetworkUsageTotals, category: NetworkCategory, host: String?) {
        guard totals != NetworkUsageTotals() else { return }
        lock.withLock {
            byCategory[category, default: NetworkUsageTotals()] = byCategory[category, default: NetworkUsageTotals()] + totals
            let key = host ?? "?"
            byHost[key, default: NetworkUsageTotals()] = byHost[key, default: NetworkUsageTotals()] + totals
        }
    }

    public func snapshot() -> [NetworkCategory: NetworkUsageTotals] {
        lock.withLock { byCategory }
    }

    public func hostSnapshot() -> [String: NetworkUsageTotals] {
        lock.withLock { byHost }
    }

    public var total: NetworkUsageTotals {
        snapshot().values.reduce(NetworkUsageTotals(), +)
    }

    public func reset() {
        lock.withLock {
            byCategory = [:]
            byHost = [:]
        }
    }
}

final class NetworkUsageTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let category: NetworkCategory
    unowned let meter: NetworkUsageMeter

    init(category: NetworkCategory, meter: NetworkUsageMeter) {
        self.category = category
        self.meter = meter
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        meter.record(metrics, category: category, host: task.originalRequest?.url?.host)
    }
}
