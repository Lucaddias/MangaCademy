import Foundation
@testable import MihonReader

/// Categorias esperadas em cada fase do cenário NBR.
/// Qualquer tráfego significativo fora delas aponta tarefa atrasada vinda de outra fase.
enum NBRPhaseExpectations {
    static let orderedPhaseNames: [String] = [
        "1-explorar",
        "2-buscar",
        "3-abrir-obra",
        "4-ler-capitulo",
        "5-atualizar-biblioteca",
        "6-reabrir-explorar",
        "7-atualizar-biblioteca-de-novo",
    ]

    static func expectedCategories(for phaseName: String) -> Set<String> {
        switch phaseName {
        case "1-explorar", "2-buscar", "6-reabrir-explorar":
            return ["catalog", "cover"]
        case "3-abrir-obra", "5-atualizar-biblioteca", "7-atualizar-biblioteca-de-novo":
            return ["catalog"]
        case "4-ler-capitulo":
            return ["catalog", "page"]
        default:
            return Set(NetworkCategory.allCases.map(\.rawValue))
        }
    }
}

/// Parâmetros de execução registrados no relatório para auditoria e reprodutibilidade.
struct NBRRunEnvironment: Codable, Equatable, Sendable {
    let query: String
    let languageFilter: String
    let settleQuietSeconds: Double
    let settleMaxSeconds: Double
    let manifestMode: String
    let catalogSources: [String]
    var dataSaverEnabled: Bool? = nil
    var readerPreload: Int? = nil
}

/// Identidade consolidada da carga executada em uma rodada do `NBRLiveBenchmark`.
struct NBRWorkloadIdentity: Codable, Equatable, Sendable {
    var exploreWorkIds: [String] = []
    var exploreWorksBySource: [String: Int] = [:]
    var exploreSourceRefsBySource: [String: Int] = [:]
    var searchWorkIds: [String] = []
    var openedWorkId: String?
    var openedWorkTitle: String?
    var openedWorkSourceIds: [String] = []
    var readChapterId: String?
    var readChapterSourceId: String?
    var readChapterNumber: Double?
    var readChapterLanguage: String?
    var readChapterTotalPages: Int?
    var libraryWorkIds: [String] = []
    var libraryWorksBySource: [String: Int] = [:]
    var reopenExploreWorkIds: [String] = []
    var reopenExploreWorksBySource: [String: Int] = [:]
    var reopenOverlapWithExplore: Double = 0
}

/// Resumo de tarefas atrasadas ou vazamentos entre fases na rodada inteira.
struct NBRDelayedSummary: Codable, Equatable, Sendable {
    var phasesWithDelayedTasks: [String] = []
    var totalPriorPhaseTasks: Int = 0
    var totalPriorPhaseBytes: Int64 = 0
    var totalTrailingTasks: Int = 0
    var totalTrailingBytes: Int64 = 0
}

/// Dados de carga executada dentro de uma fase específica.
struct NBRPhaseWorkload: Codable, Equatable, Sendable {
    var worksTarget: Int? = nil
    var worksCount: Int = 0
    var workIds: [String] = []
    var worksBySource: [String: Int] = [:]
    var coversRequested: Int = 0
    var coversCacheHits: Int = 0
    var coversSucceeded: Int = 0
    var coversFailed: Int = 0
    var chapterId: String? = nil
    var chapterTitle: String? = nil
    var chapterSourceId: String? = nil
    var chapterNumber: Double? = nil
    var chapterLanguage: String? = nil
    var chapterTotalPages: Int? = nil
    var pagesRequested: Int = 0
    var pagesSucceeded: Int = 0
    var pagesFailed: Int = 0
    var prefetchesRequested: Int = 0
    var prefetchesSucceeded: Int = 0
    var sourcesLoaded: Int = 0
    var sourcesFailed: Int = 0
    var chaptersFound: Int = 0
    var bytesPerWork: Int64? = nil
    var bytesPerCoverSucceeded: Int64? = nil
    var bytesPerPageSucceeded: Int64? = nil

    enum CodingKeys: String, CodingKey {
        case worksTarget, worksCount, workIds, worksBySource
        case coversRequested, coversCacheHits, coversSucceeded, coversFailed
        case chapterId, chapterTitle, chapterSourceId, chapterNumber, chapterLanguage, chapterTotalPages
        case pagesRequested, pagesSucceeded, pagesFailed
        case prefetchesRequested, prefetchesSucceeded
        case sourcesLoaded, sourcesFailed, chaptersFound
        case bytesPerWork, bytesPerCoverSucceeded, bytesPerPageSucceeded
    }

    init(
        worksTarget: Int? = nil,
        worksCount: Int = 0,
        workIds: [String] = [],
        worksBySource: [String: Int] = [:],
        coversRequested: Int = 0,
        coversCacheHits: Int = 0,
        coversSucceeded: Int = 0,
        coversFailed: Int = 0,
        chapterId: String? = nil,
        chapterTitle: String? = nil,
        chapterSourceId: String? = nil,
        chapterNumber: Double? = nil,
        chapterLanguage: String? = nil,
        chapterTotalPages: Int? = nil,
        pagesRequested: Int = 0,
        pagesSucceeded: Int = 0,
        pagesFailed: Int = 0,
        prefetchesRequested: Int = 0,
        prefetchesSucceeded: Int = 0,
        sourcesLoaded: Int = 0,
        sourcesFailed: Int = 0,
        chaptersFound: Int = 0,
        bytesPerWork: Int64? = nil,
        bytesPerCoverSucceeded: Int64? = nil,
        bytesPerPageSucceeded: Int64? = nil
    ) {
        self.worksTarget = worksTarget
        self.worksCount = worksCount
        self.workIds = workIds
        self.worksBySource = worksBySource
        self.coversRequested = coversRequested
        self.coversCacheHits = coversCacheHits
        self.coversSucceeded = coversSucceeded
        self.coversFailed = coversFailed
        self.chapterId = chapterId
        self.chapterTitle = chapterTitle
        self.chapterSourceId = chapterSourceId
        self.chapterNumber = chapterNumber
        self.chapterLanguage = chapterLanguage
        self.chapterTotalPages = chapterTotalPages
        self.pagesRequested = pagesRequested
        self.pagesSucceeded = pagesSucceeded
        self.pagesFailed = pagesFailed
        self.prefetchesRequested = prefetchesRequested
        self.prefetchesSucceeded = prefetchesSucceeded
        self.sourcesLoaded = sourcesLoaded
        self.sourcesFailed = sourcesFailed
        self.chaptersFound = chaptersFound
        self.bytesPerWork = bytesPerWork
        self.bytesPerCoverSucceeded = bytesPerCoverSucceeded
        self.bytesPerPageSucceeded = bytesPerPageSucceeded
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        worksTarget = try c.decodeIfPresent(Int.self, forKey: .worksTarget)
        worksCount = try c.decodeIfPresent(Int.self, forKey: .worksCount) ?? 0
        workIds = try c.decodeIfPresent([String].self, forKey: .workIds) ?? []
        worksBySource = try c.decodeIfPresent([String: Int].self, forKey: .worksBySource) ?? [:]
        coversRequested = try c.decodeIfPresent(Int.self, forKey: .coversRequested) ?? 0
        coversCacheHits = try c.decodeIfPresent(Int.self, forKey: .coversCacheHits) ?? 0
        coversSucceeded = try c.decodeIfPresent(Int.self, forKey: .coversSucceeded) ?? 0
        coversFailed = try c.decodeIfPresent(Int.self, forKey: .coversFailed) ?? 0
        chapterId = try c.decodeIfPresent(String.self, forKey: .chapterId)
        chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle)
        chapterSourceId = try c.decodeIfPresent(String.self, forKey: .chapterSourceId)
        chapterNumber = try c.decodeIfPresent(Double.self, forKey: .chapterNumber)
        chapterLanguage = try c.decodeIfPresent(String.self, forKey: .chapterLanguage)
        chapterTotalPages = try c.decodeIfPresent(Int.self, forKey: .chapterTotalPages)
        pagesRequested = try c.decodeIfPresent(Int.self, forKey: .pagesRequested) ?? 0
        pagesSucceeded = try c.decodeIfPresent(Int.self, forKey: .pagesSucceeded) ?? 0
        pagesFailed = try c.decodeIfPresent(Int.self, forKey: .pagesFailed) ?? 0
        prefetchesRequested = try c.decodeIfPresent(Int.self, forKey: .prefetchesRequested) ?? 0
        prefetchesSucceeded = try c.decodeIfPresent(Int.self, forKey: .prefetchesSucceeded) ?? 0
        sourcesLoaded = try c.decodeIfPresent(Int.self, forKey: .sourcesLoaded) ?? 0
        sourcesFailed = try c.decodeIfPresent(Int.self, forKey: .sourcesFailed) ?? 0
        chaptersFound = try c.decodeIfPresent(Int.self, forKey: .chaptersFound) ?? 0
        bytesPerWork = try c.decodeIfPresent(Int64.self, forKey: .bytesPerWork)
        bytesPerCoverSucceeded = try c.decodeIfPresent(Int64.self, forKey: .bytesPerCoverSucceeded)
        bytesPerPageSucceeded = try c.decodeIfPresent(Int64.self, forKey: .bytesPerPageSucceeded)
    }
}

/// Telemetria de atraso e contaminação entre fases para uma fase específica.
struct NBRPhaseDelayed: Codable, Equatable, Sendable {
    var priorPhaseTasks: Int = 0
    var priorPhaseBytes: Int64 = 0
    var priorPhaseByCategory: [String: NetworkUsageTotals] = [:]
    var priorPhaseHosts: [String: Int64] = [:]
    var trailingTasks: Int = 0
    var trailingBytes: Int64 = 0
    var activeURLSessionTasksAtBodyEnd: Int = 0
    var activeURLSessionTasksAtPhaseEnd: Int = 0
    var unexpectedCategories: [String] = []
    var hasDelayedTasks: Bool = false
    var settledCleanly: Bool = true
}

/// Fase do relatório NBR (retrocompatível com JSON v1 de `c357161`).
struct NBRBenchmarkPhase: Codable, Equatable, Sendable {
    let name: String
    let total: Int64
    let inPhaseTotal: Int64
    let requests: Int
    let cacheHits: Int
    let byCategory: [String: NetworkUsageTotals]
    let topHosts: [String: Int64]
    let durationMs: Int?
    let bodyDurationMs: Int?
    let settleDurationMs: Int?
    let workload: NBRPhaseWorkload?
    let delayed: NBRPhaseDelayed?

    enum CodingKeys: String, CodingKey {
        case name, total, inPhaseTotal, requests, cacheHits, byCategory, topHosts
        case durationMs, bodyDurationMs, settleDurationMs, workload, delayed
    }

    init(
        name: String,
        total: Int64,
        inPhaseTotal: Int64? = nil,
        requests: Int,
        cacheHits: Int,
        byCategory: [String: NetworkUsageTotals],
        topHosts: [String: Int64],
        durationMs: Int? = nil,
        bodyDurationMs: Int? = nil,
        settleDurationMs: Int? = nil,
        workload: NBRPhaseWorkload? = nil,
        delayed: NBRPhaseDelayed? = nil
    ) {
        self.name = name
        self.total = total
        self.inPhaseTotal = inPhaseTotal ?? total
        self.requests = requests
        self.cacheHits = cacheHits
        self.byCategory = byCategory
        self.topHosts = topHosts
        self.durationMs = durationMs
        self.bodyDurationMs = bodyDurationMs
        self.settleDurationMs = settleDurationMs
        self.workload = workload
        self.delayed = delayed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        total = try c.decode(Int64.self, forKey: .total)
        inPhaseTotal = try c.decodeIfPresent(Int64.self, forKey: .inPhaseTotal) ?? total
        requests = try c.decode(Int.self, forKey: .requests)
        cacheHits = try c.decode(Int.self, forKey: .cacheHits)
        byCategory = try c.decode([String: NetworkUsageTotals].self, forKey: .byCategory)
        topHosts = try c.decode([String: Int64].self, forKey: .topHosts)
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
        bodyDurationMs = try c.decodeIfPresent(Int.self, forKey: .bodyDurationMs)
        settleDurationMs = try c.decodeIfPresent(Int.self, forKey: .settleDurationMs)
        workload = try c.decodeIfPresent(NBRPhaseWorkload.self, forKey: .workload)
        delayed = try c.decodeIfPresent(NBRPhaseDelayed.self, forKey: .delayed)
    }
}

/// Relatório completo do cenário NBR (v2 por padrão; lê JSON v1 sem perda).
struct NBRBenchmarkReport: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var recordedAt: String?
    var total: Int64
    var inPhaseTotal: Int64
    var environment: NBRRunEnvironment?
    var workload: NBRWorkloadIdentity?
    var delayedSummary: NBRDelayedSummary?
    var phases: [NBRBenchmarkPhase]

    enum CodingKeys: String, CodingKey {
        case schemaVersion, recordedAt, total, inPhaseTotal, environment, workload, delayedSummary, phases
    }

    init(
        schemaVersion: Int = 2,
        recordedAt: String? = nil,
        total: Int64? = nil,
        inPhaseTotal: Int64? = nil,
        environment: NBRRunEnvironment? = nil,
        workload: NBRWorkloadIdentity? = nil,
        delayedSummary: NBRDelayedSummary? = nil,
        phases: [NBRBenchmarkPhase] = []
    ) {
        let computedTotal = total ?? phases.reduce(0) { $0 + $1.total }
        let computedInPhase = inPhaseTotal ?? phases.reduce(0) { $0 + $1.inPhaseTotal }
        self.schemaVersion = schemaVersion
        self.recordedAt = recordedAt
        self.total = computedTotal
        self.inPhaseTotal = computedInPhase
        self.environment = environment
        self.workload = workload
        self.delayedSummary = delayedSummary
        self.phases = phases
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPhases = try c.decode([NBRBenchmarkPhase].self, forKey: .phases)
        let decodedTotal = try c.decodeIfPresent(Int64.self, forKey: .total)
            ?? decodedPhases.reduce(0) { $0 + $1.total }
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        recordedAt = try c.decodeIfPresent(String.self, forKey: .recordedAt)
        total = decodedTotal
        inPhaseTotal = try c.decodeIfPresent(Int64.self, forKey: .inPhaseTotal) ?? decodedTotal
        environment = try c.decodeIfPresent(NBRRunEnvironment.self, forKey: .environment)
        workload = try c.decodeIfPresent(NBRWorkloadIdentity.self, forKey: .workload)
        delayedSummary = try c.decodeIfPresent(NBRDelayedSummary.self, forKey: .delayedSummary)
        phases = decodedPhases
    }
}

// MARK: - Manifesto executável de amostra fixa

struct PinnedWork: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let coverUrl: String?
    let refs: [WorkSourceRef]

    init(id: String, title: String, coverUrl: String?, refs: [WorkSourceRef]) {
        self.id = id
        self.title = title
        self.coverUrl = coverUrl
        self.refs = refs
    }

    init(work: UnifiedWork) {
        self.id = work.id
        self.title = work.title
        self.coverUrl = work.coverUrl
        self.refs = work.refs
    }

    func toUnifiedWork() -> UnifiedWork? {
        UnifiedWork(id: id, title: title, coverUrl: coverUrl, refs: refs)
    }
}

struct PinnedChapter: Codable, Equatable, Sendable {
    let id: String
    let sourceId: String
    let remoteUrl: String
    let mangaRemoteUrl: String
    let name: String
    let chapterNumber: Double
    let language: String?

    init(
        id: String,
        sourceId: String,
        remoteUrl: String,
        mangaRemoteUrl: String,
        name: String,
        chapterNumber: Double,
        language: String?
    ) {
        self.id = id
        self.sourceId = sourceId
        self.remoteUrl = remoteUrl
        self.mangaRemoteUrl = mangaRemoteUrl
        self.name = name
        self.chapterNumber = chapterNumber
        self.language = language
    }

    init(chapter: SourceChapterItem) {
        self.id = chapter.id
        self.sourceId = chapter.sourceId
        self.remoteUrl = chapter.remoteUrl
        self.mangaRemoteUrl = chapter.mangaRemoteUrl
        self.name = chapter.name
        self.chapterNumber = chapter.chapterNumber
        self.language = chapter.language
    }

    func toSourceChapter() -> SourceChapterItem {
        SourceChapterItem(
            remoteUrl: remoteUrl,
            name: name,
            chapterNumber: chapterNumber,
            orderIndex: 0,
            language: language,
            sourceId: sourceId,
            mangaRemoteUrl: mangaRemoteUrl
        )
    }
}

struct PinnedCover: Codable, Equatable, Sendable {
    let workId: String
    let sourceId: String
    let coverUrl: String
    let referer: String?
}

/// Amostra fixa serializada em JSON para repetir obra, capítulo, biblioteca e opcionalmente capas.
struct NBRSampleManifest: Codable, Equatable, Sendable {
    var schemaVersion: Int = 1
    let createdAt: String
    let searchQuery: String
    let openedWork: PinnedWork?
    let readChapter: PinnedChapter?
    let libraryWorks: [PinnedWork]
    let exploreWorkIds: [String]
    let exploreCovers: [PinnedCover]
}

// MARK: - Validade, equivalência e comparação

struct NBRSampleValidity: Codable, Equatable, Sendable {
    let isValid: Bool
    let isCompleteTelemetry: Bool
    let issues: [String]
    let warnings: [String]
    let phasesWithDelayedTasks: [String]
    let unexpectedCategoriesByPhase: [String: [String]]
}

struct NBREquivalenceAssessment: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case equivalent
        case partiallyComparable
        case notEquivalent
    }

    let status: Status
    let reasons: [String]
    let warnings: [String]
    let distanceScore: Double
    let exploreWorkOverlap: Double
    let libraryWorkOverlap: Double
    let exploreSourceL1: Double
    let maxSourceDeltaSource: String?
    let maxSourceDelta: Int?
    let delayedPhases: [String]
}

struct NBRMetricDelta: Codable, Equatable, Sendable {
    let baseline: Int64
    let candidate: Int64
    let deltaBytes: Int64
    let deltaPercent: Double
}

struct NBRPhaseComparison: Codable, Equatable, Sendable {
    let name: String
    let baselineTotal: Int64
    let candidateTotal: Int64
    let deltaPercent: Double
    let baselineInPhaseTotal: Int64
    let candidateInPhaseTotal: Int64
    let inPhaseDeltaPercent: Double
    let baselineBytesPerWork: Int64?
    let candidateBytesPerWork: Int64?
    let baselineBytesPerCover: Int64?
    let candidateBytesPerCover: Int64?
    let baselineBytesPerPage: Int64?
    let candidateBytesPerPage: Int64?
}

struct NBRPairComparison: Codable, Equatable, Sendable {
    let equivalence: NBREquivalenceAssessment
    let totalBaseline: Int64
    let totalCandidate: Int64
    let totalDeltaBytes: Int64
    let totalDeltaPercent: Double
    let inPhaseTotalBaseline: Int64
    let inPhaseTotalCandidate: Int64
    let inPhaseDeltaBytes: Int64
    let inPhaseDeltaPercent: Double
    let categoryComparisons: [String: NBRMetricDelta]
    let phaseComparisons: [NBRPhaseComparison]
}

/// Avalia validade de cada rodada, identifica amostras equivalentes e calcula deltas comparáveis.
enum NBRBenchmarkComparator {
    static func jaccard(_ a: [String], _ b: [String]) -> Double {
        let sa = Set(a)
        let sb = Set(b)
        if sa.isEmpty && sb.isEmpty { return 1.0 }
        let unionCount = sa.union(sb).count
        guard unionCount > 0 else { return 0.0 }
        return Double(sa.intersection(sb).count) / Double(unionCount)
    }

    /// Distância L1 sobre distribuições normalizadas de fontes (intervalo [0, 2]).
    static func sourceDistributionL1(_ a: [String: Int], _ b: [String: Int]) -> Double {
        let sumA = a.values.reduce(0, +)
        let sumB = b.values.reduce(0, +)
        if sumA == 0 && sumB == 0 { return 0.0 }
        if sumA == 0 || sumB == 0 { return 2.0 }
        let keys = Set(a.keys).union(b.keys)
        var distance = 0.0
        for key in keys {
            let pa = Double(a[key, default: 0]) / Double(sumA)
            let pb = Double(b[key, default: 0]) / Double(sumB)
            distance += abs(pa - pb)
        }
        return distance
    }

    /// Fonte com maior variação absoluta de obras (delta assinado: candidato - base).
    static func maxSourceCountDelta(_ a: [String: Int], _ b: [String: Int]) -> (source: String, delta: Int)? {
        let keys = Set(a.keys).union(b.keys).sorted()
        var best: (source: String, delta: Int)?
        for key in keys {
            let delta = b[key, default: 0] - a[key, default: 0]
            if best == nil || abs(delta) > abs(best!.delta) {
                best = (key, delta)
            }
        }
        return best
    }

    /// Detecta categorias com tráfego real fora do esperado para a fase (funciona em v1 e v2).
    static func unexpectedCategories(in phase: NBRBenchmarkPhase) -> [String] {
        let expected = NBRPhaseExpectations.expectedCategories(for: phase.name)
        var detected = Set<String>()
        for (cat, totals) in phase.byCategory where !expected.contains(cat) && (totals.total > 0 || totals.requests > 0) {
            detected.insert(cat)
        }
        if let explicit = phase.delayed?.unexpectedCategories {
            detected.formUnion(explicit)
        }
        return detected.sorted()
    }

    static func assessValidity(_ report: NBRBenchmarkReport) -> NBRSampleValidity {
        var issues: [String] = []
        var warnings: [String] = []
        var delayedPhases: [String] = []
        var unexpectedByPhase: [String: [String]] = [:]

        let isComplete = report.schemaVersion >= 2 && report.workload != nil
        if !isComplete {
            warnings.append("Relatório legado (schema v1) sem identidade de carga nem telemetria detalhada de atraso.")
        }

        let byName = Dictionary(report.phases.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for expectedName in NBRPhaseExpectations.orderedPhaseNames where byName[expectedName] == nil {
            issues.append("Fase obrigatória ausente: \(expectedName).")
        }

        for phase in report.phases {
            let unexpected = unexpectedCategories(in: phase)
            if !unexpected.isEmpty {
                unexpectedByPhase[phase.name] = unexpected
                warnings.append("Categoria inesperada em \(phase.name): \(unexpected.joined(separator: ", ")).")
            }
            if phase.delayed?.hasDelayedTasks == true || !unexpected.isEmpty {
                delayedPhases.append(phase.name)
                if let d = phase.delayed, d.priorPhaseTasks > 0 || d.trailingTasks > 0 || d.activeURLSessionTasksAtPhaseEnd > 0 {
                    warnings.append(
                        "\(phase.name) teve tarefas atrasadas (anteriores=\(d.priorPhaseTasks)/\(d.priorPhaseBytes)B, cauda=\(d.trailingTasks), ativasFim=\(d.activeURLSessionTasksAtPhaseEnd))."
                    )
                }
            }

            guard let w = phase.workload else { continue }
            switch phase.name {
            case "1-explorar":
                if w.worksCount < 50 {
                    issues.append("1-explorar carregou apenas \(w.worksCount) obras (mínimo esperado: 50).")
                }
                if w.coversRequested > 0 {
                    let rate = Double(w.coversSucceeded) / Double(w.coversRequested)
                    if rate < 0.85 {
                        issues.append(String(format: "1-explorar teve taxa baixa de sucesso de capas (%.1f%%: %d/%d).", rate * 100, w.coversSucceeded, w.coversRequested))
                    }
                }
            case "2-buscar":
                if w.worksCount == 0 {
                    issues.append("2-buscar terminou sem resultados.")
                }
                if w.coversRequested > 0 && w.coversSucceeded == 0 {
                    issues.append("2-buscar não exibiu nenhuma das capas solicitadas.")
                }
            case "3-abrir-obra":
                if w.sourcesLoaded < 1 || w.chaptersFound <= 0 {
                    issues.append("3-abrir-obra não carregou fontes/capítulos suficientes (fontes=\(w.sourcesLoaded), capítulos=\(w.chaptersFound)).")
                }
            case "4-ler-capitulo":
                if w.pagesRequested <= 0 || w.pagesSucceeded < w.pagesRequested {
                    issues.append("4-ler-capitulo incompleto (páginas \(w.pagesSucceeded)/\(w.pagesRequested), falhas=\(w.pagesFailed)).")
                }
            case "5-atualizar-biblioteca", "7-atualizar-biblioteca-de-novo":
                if w.worksCount <= 0 || w.sourcesLoaded <= 0 {
                    issues.append("\(phase.name) sem atualização efetiva (obras=\(w.worksCount), fontes=\(w.sourcesLoaded)).")
                }
            default:
                break
            }
        }

        let uniqueDelayed = Array(NSOrderedSet(array: delayedPhases)) as? [String] ?? delayedPhases
        return NBRSampleValidity(
            isValid: issues.isEmpty,
            isCompleteTelemetry: isComplete,
            issues: issues,
            warnings: warnings,
            phasesWithDelayedTasks: uniqueDelayed,
            unexpectedCategoriesByPhase: unexpectedByPhase
        )
    }

    static func assessEquivalence(baseline: NBRBenchmarkReport, candidate: NBRBenchmarkReport) -> NBREquivalenceAssessment {
        guard baseline.schemaVersion >= 2, candidate.schemaVersion >= 2,
              let bw = baseline.workload, let cw = candidate.workload else {
            return NBREquivalenceAssessment(
                status: .notEquivalent,
                reasons: ["Relatório legado (schema v1) sem identidade de carga; impossível provar equivalência."],
                warnings: [],
                distanceScore: 100.0,
                exploreWorkOverlap: 0,
                libraryWorkOverlap: 0,
                exploreSourceL1: 2.0,
                maxSourceDeltaSource: nil,
                maxSourceDelta: nil,
                delayedPhases: []
            )
        }

        var notEquivalentReasons: [String] = []
        var partialReasons: [String] = []
        var warnings: [String] = []

        if bw.openedWorkId == nil || cw.openedWorkId == nil || bw.openedWorkId != cw.openedWorkId {
            notEquivalentReasons.append("Obra aberta na fase 3 difere (base=\(bw.openedWorkId ?? "nil") vs candidato=\(cw.openedWorkId ?? "nil")).")
        }
        if bw.readChapterId == nil || cw.readChapterId == nil || bw.readChapterId != cw.readChapterId {
            notEquivalentReasons.append("Capítulo lido na fase 4 difere (base=\(bw.readChapterId ?? "nil") vs candidato=\(cw.readChapterId ?? "nil")).")
        }

        let basePhases = Dictionary(baseline.phases.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let candPhases = Dictionary(candidate.phases.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

        if let b4 = basePhases["4-ler-capitulo"]?.workload, let c4 = candPhases["4-ler-capitulo"]?.workload {
            if b4.pagesRequested != c4.pagesRequested || b4.pagesSucceeded != c4.pagesSucceeded {
                notEquivalentReasons.append("Páginas da fase 4 diferem (base=\(b4.pagesSucceeded)/\(b4.pagesRequested) vs candidato=\(c4.pagesSucceeded)/\(c4.pagesRequested)).")
            }
        } else {
            notEquivalentReasons.append("Telemetria da fase 4 ausente em um dos relatórios.")
        }

        var coverRatePenalty = 0.0
        for phaseName in ["1-explorar", "2-buscar"] {
            if let bwPhase = basePhases[phaseName]?.workload, let cwPhase = candPhases[phaseName]?.workload {
                let bRate = bwPhase.coversRequested > 0 ? Double(bwPhase.coversSucceeded) / Double(bwPhase.coversRequested) : 1.0
                let cRate = cwPhase.coversRequested > 0 ? Double(cwPhase.coversSucceeded) / Double(cwPhase.coversRequested) : 1.0
                let rateDiff = abs(bRate - cRate)
                let countDiff = abs(cwPhase.coversSucceeded - bwPhase.coversSucceeded)
                coverRatePenalty = max(coverRatePenalty, rateDiff)
                if rateDiff > 0.10 || countDiff > 6 {
                    notEquivalentReasons.append(
                        String(
                            format: "Sucesso de capas em %@ divergiu (base=%d/%d [%.0f%%] vs candidato=%d/%d [%.0f%%]).",
                            phaseName, bwPhase.coversSucceeded, bwPhase.coversRequested, bRate * 100,
                            cwPhase.coversSucceeded, cwPhase.coversRequested, cRate * 100
                        )
                    )
                }
            }
        }

        let sourceL1 = sourceDistributionL1(bw.exploreWorksBySource, cw.exploreWorksBySource)
        let maxDelta = maxSourceCountDelta(bw.exploreWorksBySource, cw.exploreWorksBySource)
        if sourceL1 > 0.35 || (maxDelta.map { abs($0.delta) > 6 } ?? false) {
            let detail = maxDelta.map { "\($0.source) \(($0.delta >= 0 ? "+\($0.delta)" : "\($0.delta)")) obras" } ?? "sem detalhes"
            notEquivalentReasons.append(String(format: "Mix de fontes no explorar divergiu (L1=%.2f, maior variação: %@).", sourceL1, detail))
        }

        let exploreOverlap = jaccard(bw.exploreWorkIds, cw.exploreWorkIds)
        if exploreOverlap < 0.35 {
            notEquivalentReasons.append(String(format: "Sobreposição de obras no explorar muito baixa (Jaccard=%.2f < 0.35).", exploreOverlap))
        } else if exploreOverlap < 0.60 {
            partialReasons.append(String(format: "Sobreposição moderada de obras no explorar (Jaccard=%.2f < 0.60).", exploreOverlap))
        }

        let libraryOverlap = jaccard(bw.libraryWorkIds, cw.libraryWorkIds)
        if libraryOverlap < 0.50 {
            notEquivalentReasons.append(String(format: "Biblioteca das fases 5/7 divergiu muito (Jaccard=%.2f < 0.50); use NBR_MANIFEST_READ.", libraryOverlap))
        } else if libraryOverlap < 1.0 {
            partialReasons.append(String(format: "Biblioteca das fases 5/7 parcialmente diferente (Jaccard=%.2f); recomenda-se NBR_MANIFEST_READ.", libraryOverlap))
        }

        var delayedPhases: [String] = []
        for phase in baseline.phases + candidate.phases {
            let unexpected = unexpectedCategories(in: phase)
            let hasLeak = (phase.delayed?.priorPhaseTasks ?? 0) > 0
                || (phase.delayed?.activeURLSessionTasksAtPhaseEnd ?? 0) > 0
                || !unexpected.isEmpty
            if hasLeak && !delayedPhases.contains(phase.name) {
                delayedPhases.append(phase.name)
            }
        }
        if !delayedPhases.isEmpty {
            let msg = "Tarefas atrasadas/vazamento detectados em: \(delayedPhases.joined(separator: ", ")); use inPhaseTotal para comparação limpa."
            partialReasons.append(msg)
            warnings.append(msg)
        }

        let status: NBREquivalenceAssessment.Status
        if !notEquivalentReasons.isEmpty {
            status = .notEquivalent
        } else if !partialReasons.isEmpty {
            status = .partiallyComparable
        } else {
            status = .equivalent
        }

        let distanceScore = (1.0 - exploreOverlap) * 2.0
            + (1.0 - libraryOverlap) * 2.0
            + sourceL1
            + coverRatePenalty * 2.0
            + Double(delayedPhases.count) * 0.05

        return NBREquivalenceAssessment(
            status: status,
            reasons: notEquivalentReasons + partialReasons,
            warnings: warnings,
            distanceScore: distanceScore,
            exploreWorkOverlap: exploreOverlap,
            libraryWorkOverlap: libraryOverlap,
            exploreSourceL1: sourceL1,
            maxSourceDeltaSource: maxDelta?.source,
            maxSourceDelta: maxDelta?.delta,
            delayedPhases: delayedPhases
        )
    }

    static func compare(baseline: NBRBenchmarkReport, candidate: NBRBenchmarkReport) -> NBRPairComparison {
        let eq = assessEquivalence(baseline: baseline, candidate: candidate)
        let totalDelta = candidate.total - baseline.total
        let totalPct = percentReduction(baseline: baseline.total, candidate: candidate.total)
        let inPhaseDelta = candidate.inPhaseTotal - baseline.inPhaseTotal
        let inPhasePct = percentReduction(baseline: baseline.inPhaseTotal, candidate: candidate.inPhaseTotal)

        func categoryTotals(_ report: NBRBenchmarkReport, _ category: String) -> Int64 {
            report.phases.reduce(0) { $0 + ($1.byCategory[category]?.total ?? 0) }
        }

        var categories: [String: NBRMetricDelta] = [:]
        for cat in ["catalog", "cover", "page"] {
            let b = categoryTotals(baseline, cat)
            let c = categoryTotals(candidate, cat)
            categories[cat] = NBRMetricDelta(
                baseline: b,
                candidate: c,
                deltaBytes: c - b,
                deltaPercent: percentReduction(baseline: b, candidate: c)
            )
        }

        let baseByName = Dictionary(baseline.phases.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let candByName = Dictionary(candidate.phases.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var orderedNames = NBRPhaseExpectations.orderedPhaseNames
        for p in baseline.phases + candidate.phases where !orderedNames.contains(p.name) {
            orderedNames.append(p.name)
        }

        let phaseComparisons: [NBRPhaseComparison] = orderedNames.compactMap { name in
            guard let bp = baseByName[name], let cp = candByName[name] else { return nil }
            return NBRPhaseComparison(
                name: name,
                baselineTotal: bp.total,
                candidateTotal: cp.total,
                deltaPercent: percentReduction(baseline: bp.total, candidate: cp.total),
                baselineInPhaseTotal: bp.inPhaseTotal,
                candidateInPhaseTotal: cp.inPhaseTotal,
                inPhaseDeltaPercent: percentReduction(baseline: bp.inPhaseTotal, candidate: cp.inPhaseTotal),
                baselineBytesPerWork: bp.workload?.bytesPerWork,
                candidateBytesPerWork: cp.workload?.bytesPerWork,
                baselineBytesPerCover: bp.workload?.bytesPerCoverSucceeded,
                candidateBytesPerCover: cp.workload?.bytesPerCoverSucceeded,
                baselineBytesPerPage: bp.workload?.bytesPerPageSucceeded,
                candidateBytesPerPage: cp.workload?.bytesPerPageSucceeded
            )
        }

        return NBRPairComparison(
            equivalence: eq,
            totalBaseline: baseline.total,
            totalCandidate: candidate.total,
            totalDeltaBytes: totalDelta,
            totalDeltaPercent: totalPct,
            inPhaseTotalBaseline: baseline.inPhaseTotal,
            inPhaseTotalCandidate: candidate.inPhaseTotal,
            inPhaseDeltaBytes: inPhaseDelta,
            inPhaseDeltaPercent: inPhasePct,
            categoryComparisons: categories,
            phaseComparisons: phaseComparisons
        )
    }

    static func selectComparablePairs(baselines: [NBRBenchmarkReport], candidates: [NBRBenchmarkReport]) -> [NBRPairComparison] {
        var pairs: [NBRPairComparison] = []
        for b in baselines {
            for c in candidates {
                pairs.append(compare(baseline: b, candidate: c))
            }
        }
        func rank(_ status: NBREquivalenceAssessment.Status) -> Int {
            switch status {
            case .equivalent: return 0
            case .partiallyComparable: return 1
            case .notEquivalent: return 2
            }
        }
        return pairs.sorted { lhs, rhs in
            let rl = rank(lhs.equivalence.status)
            let rr = rank(rhs.equivalence.status)
            if rl != rr { return rl < rr }
            return lhs.equivalence.distanceScore < rhs.equivalence.distanceScore
        }
    }

    /// Percentual de variação em relação à base (negativo = economia de bytes).
    private static func percentReduction(baseline: Int64, candidate: Int64) -> Double {
        guard baseline > 0 else { return candidate == 0 ? 0.0 : 100.0 }
        return Double(candidate - baseline) / Double(baseline) * 100.0
    }
}
