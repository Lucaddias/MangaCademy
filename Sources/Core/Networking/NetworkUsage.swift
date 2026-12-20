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

/// Métricas de tarefas atrasadas observadas durante uma fase do benchmark:
/// - `priorPhase*`: tarefas iniciadas antes da fase atual que terminaram durante ela (vazamento).
/// - `trailing*`: tarefas iniciadas na fase atual cujas métricas chegaram após o corpo terminar.
public struct NetworkUsageDelayedMetrics: Sendable, Equatable, Codable {
    public var priorPhaseTasks: Int
    public var priorPhaseBytes: Int64
    public var priorPhaseByCategory: [String: NetworkUsageTotals]
    public var priorPhaseHosts: [String: Int64]
    public var trailingTasks: Int
    public var trailingBytes: Int64

    public init(
        priorPhaseTasks: Int = 0,
        priorPhaseBytes: Int64 = 0,
        priorPhaseByCategory: [String: NetworkUsageTotals] = [:],
        priorPhaseHosts: [String: Int64] = [:],
        trailingTasks: Int = 0,
        trailingBytes: Int64 = 0
    ) {
        self.priorPhaseTasks = priorPhaseTasks
        self.priorPhaseBytes = priorPhaseBytes
        self.priorPhaseByCategory = priorPhaseByCategory
        self.priorPhaseHosts = priorPhaseHosts
        self.trailingTasks = trailingTasks
        self.trailingBytes = trailingBytes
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
    private var phaseStart: Date?
    private var phaseBodyEnd: Date?
    private var delayed = NetworkUsageDelayedMetrics()
    private var eventCount = 0
    private var lastActivityAt: Date?

    public init() {}

    /// Inicia uma nova fase de medição, zerando contadores e marcando o instante inicial.
    public func beginPhase(at date: Date = Date()) {
        lock.withLock {
            byCategory = [:]
            byHost = [:]
            phaseStart = date
            phaseBodyEnd = nil
            delayed = NetworkUsageDelayedMetrics()
            eventCount = 0
            lastActivityAt = nil
        }
    }

    /// Marca o término do corpo da fase; métricas registradas depois contam como atraso de cauda.
    public func markPhaseBodyEnded(at date: Date = Date()) {
        lock.withLock {
            phaseBodyEnd = date
        }
    }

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
        let taskStart = metrics.transactionMetrics.compactMap(\.fetchStartDate).min() ?? metrics.taskInterval.start
        record(totals, category: category, host: host, taskStartedAt: taskStart, recordedAt: Date())
    }

    public func record(_ totals: NetworkUsageTotals, category: NetworkCategory, host: String?) {
        record(totals, category: category, host: host, taskStartedAt: nil, recordedAt: Date())
    }

    /// Registra métricas com instante de início da tarefa e de chegada para detectar vazamentos entre fases.
    public func record(
        _ totals: NetworkUsageTotals,
        category: NetworkCategory,
        host: String?,
        taskStartedAt: Date?,
        recordedAt: Date = Date()
    ) {
        guard totals != NetworkUsageTotals() else { return }
        lock.withLock {
            byCategory[category, default: NetworkUsageTotals()] = byCategory[category, default: NetworkUsageTotals()] + totals
            let key = host ?? "?"
            byHost[key, default: NetworkUsageTotals()] = byHost[key, default: NetworkUsageTotals()] + totals
            eventCount += 1
            lastActivityAt = recordedAt

            if let phaseStart, let taskStartedAt, taskStartedAt < phaseStart {
                delayed.priorPhaseTasks += 1
                delayed.priorPhaseBytes += totals.total
                let current = delayed.priorPhaseByCategory[category.rawValue, default: NetworkUsageTotals()]
                delayed.priorPhaseByCategory[category.rawValue] = current + totals
                if totals.total > 0 || totals.requests > 0 {
                    delayed.priorPhaseHosts[key, default: 0] += totals.total
                }
            } else if let phaseBodyEnd, recordedAt > phaseBodyEnd {
                delayed.trailingTasks += 1
                delayed.trailingBytes += totals.total
            }
        }
    }

    public func snapshot() -> [NetworkCategory: NetworkUsageTotals] {
        lock.withLock { byCategory }
    }

    public func hostSnapshot() -> [String: NetworkUsageTotals] {
        lock.withLock { byHost }
    }

    public func delayedMetricsSnapshot() -> NetworkUsageDelayedMetrics {
        lock.withLock { delayed }
    }

    public func activitySnapshot() -> (events: Int, lastActivityAt: Date?) {
        lock.withLock { (eventCount, lastActivityAt) }
    }

    public var total: NetworkUsageTotals {
        snapshot().values.reduce(NetworkUsageTotals(), +)
    }

    public func reset() {
        lock.withLock {
            byCategory = [:]
            byHost = [:]
            phaseStart = nil
            phaseBodyEnd = nil
            delayed = NetworkUsageDelayedMetrics()
            eventCount = 0
            lastActivityAt = nil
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

    /// Vale para toda requisição que passa pelo medidor. O delegate da tarefa tem prioridade sobre
    /// o da sessão, então a recusa de redirecionar os serviços precisa estar aqui também.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(NetworkSecurity.redirect(to: request, from: task.currentRequest?.url, category: category))
    }
}
