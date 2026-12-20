import Foundation
import Observation

// MARK: - Erros, Saúde e Política de Roteamento

public enum SourceRouterError: LocalizedError, Equatable, Sendable {
    case sourceUnavailable(String)
    case circuitOpen(sourceName: String, until: Date)
    case invalidBaseUrl(String)

    public var errorDescription: String? {
        switch self {
        case .sourceUnavailable(let id):
            return "A fonte \(id) não está disponível."
        case .circuitOpen(let sourceName, _):
            return "\(sourceName) está temporariamente indisponível após falhas repetidas."
        case .invalidBaseUrl(let url):
            return "Domínio inválido: \(url)"
        }
    }
}

public enum SourceStatus: Equatable, Sendable {
    case unknown
    case healthy
    case degraded(failures: Int)
    case blocked(until: Date)
    case circuitOpen(until: Date)

    public var isUnavailable: Bool {
        switch self {
        case .blocked, .circuitOpen: return true
        default: return false
        }
    }
}

public struct SourceHealthSnapshot: Codable, Equatable, Sendable {
    public var consecutiveFailures: Int
    public var totalSuccesses: Int
    public var totalFailures: Int
    public var lastSuccessAt: Date?
    public var lastFailureAt: Date?
    public var lastError: String?
    public var blockedUntil: Date?
    public var cooldownUntil: Date?
    public var lastLatencyMs: Int?
    public var activeMirrorUrl: String?

    public init(
        consecutiveFailures: Int = 0,
        totalSuccesses: Int = 0,
        totalFailures: Int = 0,
        lastSuccessAt: Date? = nil,
        lastFailureAt: Date? = nil,
        lastError: String? = nil,
        blockedUntil: Date? = nil,
        cooldownUntil: Date? = nil,
        lastLatencyMs: Int? = nil,
        activeMirrorUrl: String? = nil
    ) {
        self.consecutiveFailures = consecutiveFailures
        self.totalSuccesses = totalSuccesses
        self.totalFailures = totalFailures
        self.lastSuccessAt = lastSuccessAt
        self.lastFailureAt = lastFailureAt
        self.lastError = lastError
        self.blockedUntil = blockedUntil
        self.cooldownUntil = cooldownUntil
        self.lastLatencyMs = lastLatencyMs
        self.activeMirrorUrl = activeMirrorUrl
    }
}

public struct SourceRouterPolicy: Sendable {
    public var listMaxRetries: Int
    public var detailMaxRetries: Int
    public var retryDelays: [Duration]
    public var blockedCooldown: TimeInterval
    public var failureCooldowns: [TimeInterval]
    public var nativeConcurrency: Int
    public var platformConcurrency: Int
    public var themeConcurrency: Int

    public static let `default` = SourceRouterPolicy()

    public init(
        listMaxRetries: Int = 1,
        detailMaxRetries: Int = 2,
        retryDelays: [Duration] = [.milliseconds(350), .milliseconds(900)],
        blockedCooldown: TimeInterval = 30 * 60,
        failureCooldowns: [TimeInterval] = [60, 5 * 60, 30 * 60, 2 * 3600],
        nativeConcurrency: Int = 4,
        platformConcurrency: Int = 3,
        themeConcurrency: Int = 2
    ) {
        self.listMaxRetries = max(0, listMaxRetries)
        self.detailMaxRetries = max(0, detailMaxRetries)
        self.retryDelays = retryDelays
        self.blockedCooldown = blockedCooldown
        self.failureCooldowns = failureCooldowns
        self.nativeConcurrency = max(1, nativeConcurrency)
        self.platformConcurrency = max(1, platformConcurrency)
        self.themeConcurrency = max(1, themeConcurrency)
    }

    public func concurrencyLimit(for tier: SourceTier) -> Int {
        switch tier {
        case .native: return nativeConcurrency
        case .platform: return platformConcurrency
        case .theme: return themeConcurrency
        }
    }

    public func cooldown(forConsecutiveFailures failures: Int) -> TimeInterval? {
        guard failures >= 2, !failureCooldowns.isEmpty else { return nil }
        let index = min(failures - 2, failureCooldowns.count - 1)
        return failureCooldowns[index]
    }

    public static func isRetryable(_ error: Error) -> Bool {
        if isCancellation(error) { return false }
        if let httpError = error as? HTTPError {
            switch httpError {
            case .blocked, .badURL, .parse, .insecure:
                return false
            case .badStatus(let code):
                return code == 408 || code == 429 || (500...599).contains(code)
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut,
                 .networkConnectionLost,
                 .cannotConnectToHost,
                 .dnsLookupFailed,
                 .cannotFindHost,
                 .notConnectedToInternet,
                 .resourceUnavailable,
                 .dataNotAllowed,
                 .internationalRoamingOff:
                return true
            default:
                return false
            }
        }
        return false
    }

    public static func shouldTryMirror(_ error: Error) -> Bool {
        if isCancellation(error) { return false }
        if case HTTPError.badStatus(let code) = error {
            return (500...599).contains(code)
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut,
                 .networkConnectionLost,
                 .cannotConnectToHost,
                 .dnsLookupFailed,
                 .cannotFindHost,
                 .resourceUnavailable:
                return true
            default:
                return false
            }
        }
        return false
    }

    public static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }
}

public enum SourceCatalogFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Todas"
    case native = "Nativas"
    case unhealthy = "Com falha"

    public var id: String { rawValue }
}

// MARK: - Concorrência e Coalescência

actor SourceConcurrencyGate {
    private var inFlight: [String: Int] = [:]
    private var waiters: [String: [(id: UUID, continuation: CheckedContinuation<Void, Error>)]] = [:]

    func acquire(sourceId: String, limit: Int) async throws {
        try Task.checkCancellation()
        let effectiveLimit = max(limit, 1)
        let current = inFlight[sourceId, default: 0]
        if current < effectiveLimit {
            inFlight[sourceId] = current + 1
            return
        }
        let waiterId = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters[sourceId, default: []].append((waiterId, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(sourceId: sourceId, waiterId: waiterId) }
        }
    }

    func release(sourceId: String) {
        if var list = waiters[sourceId], !list.isEmpty {
            let next = list.removeFirst()
            waiters[sourceId] = list.isEmpty ? nil : list
            next.continuation.resume(returning: ())
            return
        }
        let remaining = max(0, inFlight[sourceId, default: 0] - 1)
        inFlight[sourceId] = remaining == 0 ? nil : remaining
    }

    private func cancelWaiter(sourceId: String, waiterId: UUID) {
        guard var list = waiters[sourceId],
              let idx = list.firstIndex(where: { $0.id == waiterId }) else {
            return
        }
        let entry = list.remove(at: idx)
        waiters[sourceId] = list.isEmpty ? nil : list
        entry.continuation.resume(throwing: CancellationError())
    }
}

actor InFlightCoalescer<Value: Sendable> {
    private struct Entry {
        let id: UUID
        var waiters: [UUID: CheckedContinuation<Value, Error>]
        let task: Task<Value, Error>
    }

    private var active: [String: Entry] = [:]

    func run(key: String, operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let waiterId = UUID()

        let value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if var existing = active[key] {
                    existing.waiters[waiterId] = continuation
                    active[key] = existing
                } else {
                    let task = Task.detached {
                        try await operation()
                    }
                    let entryId = UUID()
                    active[key] = Entry(id: entryId, waiters: [waiterId: continuation], task: task)
                    Task.detached { [weak self] in
                        let result: Result<Value, Error>
                        do {
                            result = .success(try await task.value)
                        } catch {
                            result = .failure(error)
                        }
                        await self?.finish(key: key, entryId: entryId, result: result)
                    }
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(key: key, waiterId: waiterId) }
        }
        try Task.checkCancellation()
        return value
    }

    private func cancelWaiter(key: String, waiterId: UUID) {
        guard var entry = active[key],
              let continuation = entry.waiters.removeValue(forKey: waiterId) else {
            return
        }
        if entry.waiters.isEmpty {
            entry.task.cancel()
            active.removeValue(forKey: key)
        } else {
            active[key] = entry
        }
        continuation.resume(throwing: CancellationError())
    }

    private func finish(key: String, entryId: UUID, result: Result<Value, Error>) {
        guard let entry = active[key], entry.id == entryId else { return }
        active.removeValue(forKey: key)
        for continuation in entry.waiters.values {
            continuation.resume(with: result)
        }
    }
}

// MARK: - Normalização Defensiva

enum SourceResponseNormalizer {
    static func normalizePage(_ page: SourceMangaPage, definition: SourceDefinition) -> SourceMangaPage {
        let sourceId = definition.id
        let sourceLanguage = definition.normalizedLanguage
        var seenIds = Set<String>()
        var items: [SourceMangaItem] = []
        items.reserveCapacity(page.items.count)

        for raw in page.items {
            let title = raw.title.trimmed
            let remoteUrl = raw.remoteUrl.trimmed
            guard !title.isEmpty, !remoteUrl.isEmpty else { continue }
            guard !ContentFilter.isAdult(genres: raw.genres),
                  definition.isSafe || raw.isConfirmedNonAdult else { continue }
            let itemId = "\(sourceId):\(remoteUrl)"
            guard seenIds.insert(itemId).inserted else { continue }

            let rawLanguages = uniqueOrdered(raw.languages.map(LanguageCode.normalize).filter { !$0.isEmpty })
            let languages: [String]
            if !rawLanguages.isEmpty {
                languages = rawLanguages
            } else if sourceLanguage != "all" {
                languages = [sourceLanguage]
            } else {
                languages = []
            }

            items.append(
                SourceMangaItem(
                    sourceId: sourceId,
                    remoteUrl: remoteUrl,
                    title: title,
                    coverUrl: raw.coverUrl?.trimmed.nilIfEmpty,
                    status: raw.status?.trimmed.nilIfEmpty,
                    languages: languages,
                    altTitles: uniqueOrdered(raw.altTitles.map(\.trimmed).filter { !$0.isEmpty }),
                    genres: uniqueCaseInsensitive(raw.genres.map(\.trimmed).filter { !$0.isEmpty }),
                    hasFullMetadata: raw.hasFullMetadata,
                    latestChapterName: raw.latestChapterName?.trimmed.nilIfEmpty,
                    latestChapterDate: raw.latestChapterDate,
                    isConfirmedNonAdult: raw.isConfirmedNonAdult
                )
            )
        }
        return SourceMangaPage(items: items, hasNextPage: page.hasNextPage)
    }

    static func normalizeDetail(_ detail: SourceMangaDetail, remoteUrl: String) -> SourceMangaDetail {
        let resolvedRemote = detail.remoteUrl.trimmed.nilIfEmpty ?? remoteUrl
        let title = detail.title.trimmed.nilIfEmpty ?? resolvedRemote
        return SourceMangaDetail(
            remoteUrl: resolvedRemote,
            title: title,
            author: detail.author?.trimmed.nilIfEmpty,
            artist: detail.artist?.trimmed.nilIfEmpty,
            description: detail.description?.trimmed.nilIfEmpty,
            genres: uniqueCaseInsensitive(detail.genres.map(\.trimmed).filter { !$0.isEmpty }),
            status: detail.status,
            coverUrl: detail.coverUrl?.trimmed.nilIfEmpty,
            altTitles: uniqueOrdered(detail.altTitles.map(\.trimmed).filter { !$0.isEmpty })
        )
    }

    static func normalizeChapters(
        _ chapters: [SourceChapterItem],
        sourceId: String,
        sourceLanguage: String,
        mangaRemoteUrl: String
    ) -> [SourceChapterItem] {
        let fallbackLang = sourceLanguage == "all" ? nil : sourceLanguage
        var seen = Set<String>()
        var result: [SourceChapterItem] = []
        result.reserveCapacity(chapters.count)

        for raw in chapters {
            let remote = raw.remoteUrl.trimmed
            guard !remote.isEmpty, seen.insert(remote).inserted else { continue }
            let name = raw.name.trimmed.nilIfEmpty ?? remote
            let lang = raw.language.map(LanguageCode.normalize) ?? fallbackLang
            let effectiveSourceId = raw.sourceId.trimmed.nilIfEmpty ?? sourceId
            let effectiveMangaUrl = raw.mangaRemoteUrl.trimmed.nilIfEmpty ?? mangaRemoteUrl
            result.append(
                SourceChapterItem(
                    remoteUrl: remote,
                    name: name,
                    chapterNumber: raw.chapterNumber,
                    orderIndex: result.count,
                    scanlator: raw.scanlator?.trimmed.nilIfEmpty,
                    uploadDate: raw.uploadDate,
                    language: lang,
                    sourceId: effectiveSourceId,
                    mangaRemoteUrl: effectiveMangaUrl
                )
            )
        }
        return result
    }

    static func normalizePages(_ pages: [SourcePageItem], defaultReferer: String?) -> [SourcePageItem] {
        var seen = Set<String>()
        var result: [SourcePageItem] = []
        result.reserveCapacity(pages.count)

        for raw in pages {
            let imgUrl = raw.imageUrl.trimmed
            guard !imgUrl.isEmpty, seen.insert(imgUrl).inserted else { continue }
            result.append(
                SourcePageItem(
                    pageNumber: result.count + 1,
                    imageUrl: imgUrl,
                    width: raw.width,
                    height: raw.height,
                    referer: raw.referer?.trimmed.nilIfEmpty ?? defaultReferer,
                    dataSaverUrl: raw.dataSaverUrl?.trimmed.nilIfEmpty
                )
            )
        }
        return result
    }

    private static func uniqueOrdered(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private static func uniqueCaseInsensitive(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.lowercased()).inserted }
    }
}

// MARK: - Wrappers Roteados

private struct SourceDetailBundle: Sendable {
    let detail: SourceMangaDetail
    let chapters: [SourceChapterItem]
}

private struct ChapterListBox: Sendable {
    let chapters: [SourceChapterItem]?
}

private struct ChapterSummaryBox: Sendable {
    let summary: SourceChapterSummary?
}

private struct RawSourceBox: @unchecked Sendable {
    let source: MangaSource
}

public class RoutedMangaSource: MangaSource, @unchecked Sendable {
    fileprivate let router: SourceRouter
    public let definition: SourceDefinition
    fileprivate let rawSource: MangaSource
    fileprivate let scopeKey: String

    init(router: SourceRouter, definition: SourceDefinition, rawSource: MangaSource, scopeKey: String = "default") {
        self.router = router
        self.definition = definition
        self.rawSource = rawSource
        self.scopeKey = scopeKey
    }

    public var id: String { definition.id }
    public var name: String { definition.name }
    public var language: String { definition.normalizedLanguage }
    public var baseUrl: String { router.activeBaseUrl(for: definition.id) ?? rawSource.baseUrl }
    public var imageReferer: String? {
        if let active = router.activeRawSource(for: definition.id), scopeKey == "default" {
            return active.imageReferer
        }
        return rawSource.imageReferer
    }

    public func fetchPopular(page: Int) async throws -> SourceMangaPage {
        try await router.performList(
            definition: definition,
            rawSource: currentRawSource(),
            scopeKey: scopeKey,
            cacheKey: "popular:\(page)"
        ) { try await $0.fetchPopular(page: page) }
    }

    public func fetchLatest(page: Int) async throws -> SourceMangaPage {
        try await router.performList(
            definition: definition,
            rawSource: currentRawSource(),
            scopeKey: scopeKey,
            cacheKey: "latest:\(page)"
        ) { try await $0.fetchLatest(page: page) }
    }

    public func search(query: String, page: Int) async throws -> SourceMangaPage {
        let normalizedQuery = query.trimmed.lowercased()
        return try await router.performList(
            definition: definition,
            rawSource: currentRawSource(),
            scopeKey: scopeKey,
            cacheKey: "search:\(normalizedQuery):\(page)"
        ) { try await $0.search(query: query, page: page) }
    }

    public func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        try await router.performDetails(definition: definition, rawSource: currentRawSource(), remoteUrl: remoteUrl)
    }

    public func fetchMetadata(remoteUrl: String) async throws -> SourceMangaDetail {
        try await router.performMetadata(definition: definition, rawSource: currentRawSource(), remoteUrl: remoteUrl)
    }

    public var supportsRecentChapterList: Bool { currentRawSource().supportsRecentChapterList }

    public func fetchChapterList(remoteUrl: String, languages: [String], limit: Int?) async throws -> [SourceChapterItem]? {
        try await router.performChapterList(
            definition: definition, rawSource: currentRawSource(),
            remoteUrl: remoteUrl, languages: languages, limit: limit
        )
    }

    public var supportsChapterSummary: Bool { currentRawSource().supportsChapterSummary }

    public func fetchChapterSummary(remoteUrl: String) async throws -> SourceChapterSummary? {
        try await router.performChapterSummary(definition: definition, rawSource: currentRawSource(), remoteUrl: remoteUrl)
    }

    public func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] {
        try await router.performPages(
            definition: definition,
            rawSource: currentRawSource(),
            chapterRemoteUrl: chapterRemoteUrl,
            mangaRemoteUrl: mangaRemoteUrl
        )
    }

    fileprivate func currentRawSource() -> MangaSource {
        if scopeKey == "default", let latest = router.activeRawSource(for: definition.id) {
            return latest
        }
        return rawSource
    }
}

public final class RoutedLanguageScopedSource: RoutedMangaSource, LanguageScopedSource, @unchecked Sendable {
    public func scoped(to filter: LanguageFilter) -> MangaSource? {
        guard let scopedRaw = (currentRawSource() as? LanguageScopedSource)?.scoped(to: filter) else {
            return nil
        }
        return RoutedLanguageScopedSource(
            router: router,
            definition: definition,
            rawSource: scopedRaw,
            scopeKey: filter.rawValue
        )
    }
}

// MARK: - SourceRouter

@Observable
public final class SourceRouter {
    public static let shared = SourceRouter()

    private static let healthStorageKey = "source_router_health_v1"
    private static let overridesStorageKey = "source_router_domain_overrides_v1"

    public private(set) var sources: [MangaSource] = []
    public private(set) var definitions: [SourceDefinition] = []
    public private(set) var healthBySource: [String: SourceHealthSnapshot] = [:]
    public private(set) var domainOverrides: [String: String] = [:]
    public private(set) var isProbing = false
    public private(set) var lastHealthCheck: Date?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let policy: SourceRouterPolicy
    @ObservationIgnored private let rawSourceFactory: (SourceDefinition, String) -> MangaSource?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let lock = NSLock()

    @ObservationIgnored private var byId: [String: RoutedMangaSource] = [:]
    @ObservationIgnored private var definitionsById: [String: SourceDefinition] = [:]
    @ObservationIgnored private var rawSourcesById: [String: MangaSource] = [:]
    @ObservationIgnored private var legacyIdToSourceId: [String: String] = [:]
    @ObservationIgnored private var mixedIds: Set<String> = []
    @ObservationIgnored private var safeIds: Set<String> = []
    @ObservationIgnored private var lockedHealth: [String: SourceHealthSnapshot] = [:]
    @ObservationIgnored private var lockedOverrides: [String: String] = [:]

    @ObservationIgnored private let concurrencyGate = SourceConcurrencyGate()
    @ObservationIgnored private let pageCoalescer = InFlightCoalescer<SourceMangaPage>()
    @ObservationIgnored private let detailCoalescer = InFlightCoalescer<SourceDetailBundle>()
    @ObservationIgnored private let metadataCoalescer = InFlightCoalescer<SourceMangaDetail>()
    @ObservationIgnored private let pagesCoalescer = InFlightCoalescer<[SourcePageItem]>()
    @ObservationIgnored private let chapterListCoalescer = InFlightCoalescer<ChapterListBox>()
    @ObservationIgnored private let chapterSummaryCoalescer = InFlightCoalescer<ChapterSummaryBox>()

    public init(
        definitions: [SourceDefinition]? = nil,
        defaults: UserDefaults = .standard,
        policy: SourceRouterPolicy = .default,
        now: @escaping @Sendable () -> Date = { Date() },
        rawSourceFactory: ((SourceDefinition, String) -> MangaSource?)? = nil
    ) {
        self.defaults = defaults
        self.policy = policy
        self.now = now
        self.rawSourceFactory = rawSourceFactory ?? Self.defaultRawSource(for:baseUrl:)

        let loadedCatalog = (definitions ?? SourceCatalogLoader.loadBundled().sources).filter { !$0.isNsfw }
        if let rawOverrides = defaults.dictionary(forKey: Self.overridesStorageKey) as? [String: String] {
            // Versões antigas aceitavam HTTP e IPs da rede local.
            self.lockedOverrides = rawOverrides.compactMapValues(Self.migratedOverride)
            if lockedOverrides != rawOverrides { defaults.set(lockedOverrides, forKey: Self.overridesStorageKey) }
        }
        if let data = defaults.data(forKey: Self.healthStorageKey),
           let decoded = try? JSONDecoder().decode([String: SourceHealthSnapshot].self, from: data) {
            self.lockedHealth = decoded
        }

        self.definitions = loadedCatalog
        self.domainOverrides = self.lockedOverrides
        self.healthBySource = self.lockedHealth
        rebuildInternal(with: loadedCatalog)
    }

    public var totalSourceCount: Int {
        lock.withLock { sources.count }
    }

    public var nativeSourceCount: Int {
        lock.withLock { definitions.filter { $0.tier == .native }.count }
    }

    public var unhealthySourceCount: Int {
        let current = now()
        return lock.withLock {
            definitions.filter { def in
                Self.evaluateStatus(lockedHealth[def.id], now: current).isUnavailable
            }.count
        }
    }

    // MARK: - Registro e consulta

    private func rebuildInternal(with catalog: [SourceDefinition]) {
        let filteredCatalog = catalog.filter { !$0.isNsfw }
        var builtSources: [RoutedMangaSource] = []
        var builtById: [String: RoutedMangaSource] = [:]
        var builtDefs: [String: SourceDefinition] = [:]
        var builtRaw: [String: MangaSource] = [:]
        var legacyMap: [String: String] = [:]
        var mixed: Set<String> = []
        var safe: Set<String> = []

        for def in filteredCatalog {
            guard builtById[def.id] == nil else { continue }
            let activeUrl = lockedOverrides[def.id]
                ?? lockedHealth[def.id]?.activeMirrorUrl
                ?? def.normalizedBaseUrl
            guard let raw = rawSourceFactory(def, activeUrl) else { continue }
            let routed = wrap(definition: def, rawSource: raw)
            builtSources.append(routed)
            builtById[def.id] = routed
            builtDefs[def.id] = def
            builtRaw[def.id] = raw
            for legacyId in def.legacyIds ?? [] {
                legacyMap[legacyId] = def.id
            }
            if def.contentWarning == "MIXED" { mixed.insert(def.id) }
            if def.isSafe { safe.insert(def.id) }
        }

        lock.lock()
        definitions = filteredCatalog
        sources = builtSources
        byId = builtById
        definitionsById = builtDefs
        rawSourcesById = builtRaw
        legacyIdToSourceId = legacyMap
        mixedIds = mixed
        safeIds = safe
        lock.unlock()
    }

    private func wrap(definition: SourceDefinition, rawSource: MangaSource) -> RoutedMangaSource {
        if rawSource is LanguageScopedSource {
            return RoutedLanguageScopedSource(router: self, definition: definition, rawSource: rawSource)
        }
        return RoutedMangaSource(router: self, definition: definition, rawSource: rawSource)
    }

    public static func defaultRawSource(for definition: SourceDefinition, baseUrl: String) -> MangaSource? {
        let cleanBase = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
        let lang = definition.normalizedLanguage
        let engine = definition.engine
        switch engine.type {
        #if NEXUS_INTEGRATION
        case "nexustoons":
            return NexusToonsSource(baseUrl: cleanBase)
        #endif
        case "asurascans":
            return AsuraScansSource(baseUrl: cleanBase)
        case "mangadex":
            return MangaDexSource()
        case "weebcentral":
            return WeebCentralSource(baseUrl: cleanBase)
        case "madara":
            return MadaraSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "mangathemesia":
            return MangaThemesiaSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "zeistmanga":
            return ZeistMangaSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "keyoapp":
            return KeyoappSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "iken":
            return IkenSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "pizzareader":
            return PizzaReaderSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "mangacatalog":
            return MangaCatalogSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "yiimanga":
            return YiiMangaSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "mangahub":
            return MangaHubSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "foolslide":
            return FoolSlideSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "guya":
            return GuyaSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "mmrcms":
            return MMRCMSSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "keyoappv2":
            return KeyoappV2Source(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "webtoons":
            return WebtoonsSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "namicomi":
            return NamiComiSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "globalcomix":
            return GlobalComixSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "mangaball":
            return MangaBallSource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        case "comicfury":
            return ComicFurySource(id: definition.id, name: definition.name, language: lang, baseUrl: cleanBase, config: engine)
        default:
            return nil
        }
    }

    public func getSource(id: String) -> MangaSource? {
        lock.withLock { byId[id] }
    }

    public func definition(for id: String) -> SourceDefinition? {
        lock.withLock { definitionsById[id] }
    }

    public func sourceName(id: String) -> String {
        getSource(id: id)?.name ?? id
    }

    public func isMixed(_ sourceId: String) -> Bool {
        lock.withLock { mixedIds.contains(sourceId) }
    }

    fileprivate func activeRawSource(for id: String) -> MangaSource? {
        lock.withLock { rawSourcesById[id] }
    }

    public func activeBaseUrl(for id: String) -> String? {
        lock.withLock {
            lockedOverrides[id] ?? lockedHealth[id]?.activeMirrorUrl ?? definitionsById[id]?.normalizedBaseUrl
        }
    }

    public func browsableSources(includeDisabled: Bool = false) -> [MangaSource] {
        let all = lock.withLock { sources }
        let settings = SourceSettings.shared
        return all.filter { includeDisabled || settings.isEnabled($0) }
    }

    public func catalogSources(for filter: LanguageFilter) -> [MangaSource] {
        let current = now()
        let (all, safe, defs, healthMap, overrides) = lock.withLock {
            (sources, safeIds, definitionsById, lockedHealth, lockedOverrides)
        }
        let preferred = filter.preferredLanguages
        let settings = SourceSettings.shared

        func rank(_ s: MangaSource) -> (Int, Int, Int, Int, Int, String) {
            let status = Self.evaluateStatus(healthMap[s.id], now: current)
            let unavailableRank = status.isUnavailable ? 1 : 0
            let tier = defs[s.id]?.tier ?? .theme
            let tierPriority: Int
            if s.id == "mangadex" {
                tierPriority = 0
            } else {
                switch tier {
                case .native: tierPriority = 1
                case .platform: tierPriority = 2
                case .theme: tierPriority = 3
                }
            }
            let healthRank: Int
            switch status {
            case .healthy: healthRank = 0
            case .unknown: healthRank = 1
            case .degraded: healthRank = 2
            case .blocked, .circuitOpen: healthRank = 3
            }
            let langRank = preferred.firstIndex(of: s.language) ?? preferred.count
            let safeRank = safe.contains(s.id) ? 0 : 1
            return (unavailableRank, tierPriority, healthRank, langRank, safeRank, s.name.lowercased())
        }

        return all
            .filter { source in
                settings.isEnabled(source)
                    && (defs[source.id]?.requiresBaseUrlOverride != true || overrides[source.id] != nil)
            }
            .compactMap { source -> MangaSource? in
                if let scoped = source as? LanguageScopedSource {
                    return scoped.scoped(to: filter)
                }
                if source.language == "all" { return filter == .all ? source : nil }
                return filter.matches(source.language) ? source : nil
            }
            .sorted { rank($0) < rank($1) }
    }

    public func prioritized(_ input: [MangaSource]) -> [MangaSource] {
        let current = now()
        let healthMap = lock.withLock { lockedHealth }
        let healthy = input.filter { !Self.evaluateStatus(healthMap[$0.id], now: current).isUnavailable }
        let unavailable = input.filter { Self.evaluateStatus(healthMap[$0.id], now: current).isUnavailable }
        return healthy + unavailable
    }

    public func resolveLegacySourceId(_ legacyNumericId: String, name: String? = nil) -> String? {
        let trimmedId = legacyNumericId.trimmed
        let legacyKey = "ky-\(trimmedId)"
        let resolvedFromMap: String? = lock.withLock {
            if byId[legacyKey] != nil { return legacyKey }
            return legacyIdToSourceId[trimmedId]
        }
        if let resolvedFromMap { return resolvedFromMap }

        guard let name = name?.trimmed, !name.isEmpty else { return nil }
        if name.localizedCaseInsensitiveContains("mangadex") { return "mangadex" }
        if name.localizedCaseInsensitiveContains("asura scans") || name.localizedCaseInsensitiveContains("asurascans") {
            return "asurascans"
        }
        if name.localizedCaseInsensitiveContains("nexus toons") || name.localizedCaseInsensitiveContains("nexustoons") {
            return "nexustoons"
        }
        if name.localizedCaseInsensitiveContains("weeb central") || name.localizedCaseInsensitiveContains("weebcentral") {
            return "weebcentral"
        }
        return nil
    }

    public func filterDefinitions(
        query: String,
        language: LanguageFilter,
        filter: SourceCatalogFilter = .all
    ) -> [SourceDefinition] {
        let current = now()
        let (defs, healthMap, overrides) = lock.withLock { (definitions, lockedHealth, lockedOverrides) }
        let q = query.trimmed.localizedLowercase

        return defs.filter { def in
            switch filter {
            case .all: break
            case .native:
                if def.tier != .native { return false }
            case .unhealthy:
                let st = Self.evaluateStatus(healthMap[def.id], now: current)
                switch st {
                case .degraded, .blocked, .circuitOpen: break
                default: return false
                }
            }
            if language != .all {
                let norm = def.normalizedLanguage
                if def.id == "mangadex" {
                    // MangaDex participa de todos os filtros de idioma.
                } else if !language.matches(norm) {
                    return false
                }
            }
            if !q.isEmpty {
                let activeUrl = (overrides[def.id] ?? def.normalizedBaseUrl).localizedLowercase
                return def.name.localizedLowercase.contains(q)
                    || def.engine.type.localizedLowercase.contains(q)
                    || def.baseUrl.localizedLowercase.contains(q)
                    || activeUrl.contains(q)
            }
            return true
        }.sorted { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    // MARK: - Roteamento direto por sourceId

    public func fetchPopular(sourceId: String, page: Int) async throws -> SourceMangaPage {
        guard let source = getSource(id: sourceId) else { throw SourceRouterError.sourceUnavailable(sourceId) }
        return try await source.fetchPopular(page: page)
    }

    public func fetchLatest(sourceId: String, page: Int) async throws -> SourceMangaPage {
        guard let source = getSource(id: sourceId) else { throw SourceRouterError.sourceUnavailable(sourceId) }
        return try await source.fetchLatest(page: page)
    }

    public func search(sourceId: String, query: String, page: Int) async throws -> SourceMangaPage {
        guard let source = getSource(id: sourceId) else { throw SourceRouterError.sourceUnavailable(sourceId) }
        return try await source.search(query: query, page: page)
    }

    public func fetchDetails(sourceId: String, remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        guard let source = getSource(id: sourceId) else { throw SourceRouterError.sourceUnavailable(sourceId) }
        return try await source.fetchDetails(remoteUrl: remoteUrl)
    }

    public func fetchMetadata(sourceId: String, remoteUrl: String) async throws -> SourceMangaDetail {
        guard let source = getSource(id: sourceId) else { throw SourceRouterError.sourceUnavailable(sourceId) }
        return try await source.fetchMetadata(remoteUrl: remoteUrl)
    }

    public func fetchPages(sourceId: String, chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] {
        guard let source = getSource(id: sourceId) else { throw SourceRouterError.sourceUnavailable(sourceId) }
        return try await source.fetchPages(chapterRemoteUrl: chapterRemoteUrl, mangaRemoteUrl: mangaRemoteUrl)
    }

    // MARK: - Gestão de Saúde e Domínio

    public func status(for sourceId: String, now checkDate: Date? = nil) -> SourceStatus {
        let current = checkDate ?? now()
        return lock.withLock {
            Self.evaluateStatus(lockedHealth[sourceId], now: current)
        }
    }

    public func health(for sourceId: String) -> SourceHealthSnapshot {
        lock.withLock { lockedHealth[sourceId] ?? SourceHealthSnapshot() }
    }

    /// O que fazer com um domínio digitado para uma fonte.
    public enum BaseUrlOverrideDecision: Equatable, Sendable {
        /// Host do catálogo (ou subdomínio dele): pode salvar.
        case accepted
        /// HTTPS e público, mas fora do catálogo: só com confirmação do usuário para este host.
        case needsConfirmation(host: String)
        /// Não é HTTPS, tem credenciais na URL ou aponta para a rede local.
        case rejected
    }

    public func evaluateBaseUrlOverride(_ url: String) -> BaseUrlOverrideDecision {
        // `encodedHost` mostra domínios com letras parecidas em punycode (`xn--…`).
        guard let base = NetworkSecurity.normalizedBaseUrl(url),
              let host = URLComponents(string: base)?.encodedHost?.lowercased() else { return .rejected }
        return isCatalogHost(host) ? .accepted : .needsConfirmation(host: host)
    }

    private func isCatalogHost(_ host: String) -> Bool {
        let known = lock.withLock { definitions }
            .flatMap { [$0.baseUrl] + ($0.mirrors ?? []) }
            .compactMap { URL(string: $0)?.host?.lowercased() }
            .filter(NetworkSecurity.isPublicHost)
            .map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
        return known.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Override salvo por uma versão antiga: HTTP vira HTTPS e o que não é público some.
    private static func migratedOverride(_ raw: String) -> String? {
        URL(string: raw).flatMap(NetworkSecurity.secured).flatMap { NetworkSecurity.normalizedBaseUrl($0.absoluteString) }
    }

    /// Troca o domínio de uma fonte (`nil` ou vazio volta ao padrão). Um host fora do catálogo só é
    /// aceito quando `confirmedHost` é o host que o usuário viu e confirmou.
    @discardableResult
    public func setBaseUrlOverride(_ url: String?, for sourceId: String, confirmedHost: String? = nil) -> Bool {
        let trimmed = url?.trimmed
        let normalizedOverride: String?
        if let trimmed, !trimmed.isEmpty {
            switch evaluateBaseUrlOverride(trimmed) {
            case .accepted: break
            case .needsConfirmation(let host): guard host == confirmedHost else { return false }
            case .rejected: return false
            }
            normalizedOverride = NetworkSecurity.normalizedBaseUrl(trimmed)
        } else {
            normalizedOverride = nil
        }

        let updatedOverrides: [String: String]
        let updatedHealth: [String: SourceHealthSnapshot]
        let def: SourceDefinition?

        lock.lock()
        def = definitionsById[sourceId]
        if let normalizedOverride {
            lockedOverrides[sourceId] = normalizedOverride
        } else {
            lockedOverrides.removeValue(forKey: sourceId)
        }
        // Limpa mirror ativo e cooldown ao trocar manualmente de domínio
        if var snap = lockedHealth[sourceId] {
            snap.activeMirrorUrl = nil
            snap.blockedUntil = nil
            snap.cooldownUntil = nil
            snap.consecutiveFailures = 0
            lockedHealth[sourceId] = snap
        }
        updatedOverrides = lockedOverrides
        updatedHealth = lockedHealth
        let targetBase = normalizedOverride ?? def?.normalizedBaseUrl
        lock.unlock()

        if let def, let targetBase, let newRaw = rawSourceFactory(def, targetBase) {
            lock.withLock {
                rawSourcesById[sourceId] = newRaw
            }
        }

        persistOverrides(updatedOverrides)
        persistHealth(updatedHealth)
        syncObservableState(overrides: updatedOverrides, health: updatedHealth)
        return true
    }

    public func resetHealth(for sourceId: String) {
        let updatedHealth: [String: SourceHealthSnapshot] = lock.withLock {
            lockedHealth.removeValue(forKey: sourceId)
            return lockedHealth
        }
        persistHealth(updatedHealth)
        syncObservableState(health: updatedHealth)
    }

    public func resetAllHealth() {
        lock.withLock { lockedHealth.removeAll() }
        persistHealth([:])
        syncObservableState(health: [:])
    }

    @MainActor
    public func probeHealth(sourceId: String) async {
        let context: (def: SourceDefinition, raw: MangaSource)? = lock.withLock {
            guard let def = definitionsById[sourceId], let raw = rawSourcesById[sourceId] else { return nil }
            return (def, raw)
        }
        guard let context else { return }
        _ = try? await performList(
            definition: context.def,
            rawSource: context.raw,
            scopeKey: "probe",
            cacheKey: "probe:\(UUID().uuidString)",
            bypassCircuitBreaker: true
        ) { try await $0.fetchPopular(page: 1) }
    }

    @MainActor
    public func probeNativeSources() async {
        guard !isProbing else { return }
        isProbing = true
        defer {
            isProbing = false
            lastHealthCheck = now()
        }
        let nativeIds = lock.withLock { definitions.filter { $0.tier == .native }.map(\.id) }
        await withTaskGroup(of: Void.self) { group in
            for id in nativeIds {
                group.addTask { await self.probeHealth(sourceId: id) }
            }
        }
    }

    // MARK: - Pipeline de Execução

    fileprivate func performList(
        definition: SourceDefinition,
        rawSource: MangaSource,
        scopeKey: String,
        cacheKey: String,
        bypassCircuitBreaker: Bool = false,
        operation: @escaping @Sendable (MangaSource) async throws -> SourceMangaPage
    ) async throws -> SourceMangaPage {
        let fullKey = "\(definition.id)|\(scopeKey)|\(cacheKey)"
        let rawBox = RawSourceBox(source: rawSource)
        let page = try await pageCoalescer.run(key: fullKey) { [self] in
            try await self.executeWithResilience(
                definition: definition,
                initialRawSource: rawBox.source,
                maxRetries: self.policy.listMaxRetries,
                bypassCircuitBreaker: bypassCircuitBreaker,
                operation: operation
            )
        }
        return SourceResponseNormalizer.normalizePage(page, definition: definition)
    }

    fileprivate func performDetails(
        definition: SourceDefinition,
        rawSource: MangaSource,
        remoteUrl: String
    ) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        let fullKey = "\(definition.id)|details|\(remoteUrl)"
        let rawBox = RawSourceBox(source: rawSource)
        let bundle = try await detailCoalescer.run(key: fullKey) { [self] in
            try await self.executeWithResilience(
                definition: definition,
                initialRawSource: rawBox.source,
                maxRetries: self.policy.detailMaxRetries
            ) { source in
                let (detail, chapters) = try await source.fetchDetails(remoteUrl: remoteUrl)
                return SourceDetailBundle(detail: detail, chapters: chapters)
            }
        }
        let detail = SourceResponseNormalizer.normalizeDetail(bundle.detail, remoteUrl: remoteUrl)
        let chapters = SourceResponseNormalizer.normalizeChapters(
            bundle.chapters,
            sourceId: definition.id,
            sourceLanguage: definition.normalizedLanguage,
            mangaRemoteUrl: remoteUrl
        )
        return (detail, chapters)
    }

    fileprivate func performMetadata(
        definition: SourceDefinition,
        rawSource: MangaSource,
        remoteUrl: String
    ) async throws -> SourceMangaDetail {
        let fullKey = "\(definition.id)|metadata|\(remoteUrl)"
        let rawBox = RawSourceBox(source: rawSource)
        let detail = try await metadataCoalescer.run(key: fullKey) { [self] in
            try await self.executeWithResilience(
                definition: definition,
                initialRawSource: rawBox.source,
                maxRetries: self.policy.detailMaxRetries
            ) { source in
                try await source.fetchMetadata(remoteUrl: remoteUrl)
            }
        }
        return SourceResponseNormalizer.normalizeDetail(detail, remoteUrl: remoteUrl)
    }

    fileprivate func performChapterList(
        definition: SourceDefinition,
        rawSource: MangaSource,
        remoteUrl: String,
        languages: [String],
        limit: Int?
    ) async throws -> [SourceChapterItem]? {
        let fullKey = "\(definition.id)|chapters|\(remoteUrl)|\(languages.joined(separator: ","))|\(limit ?? 0)"
        let rawBox = RawSourceBox(source: rawSource)
        let box = try await chapterListCoalescer.run(key: fullKey) { [self] in
            try await self.executeWithResilience(
                definition: definition,
                initialRawSource: rawBox.source,
                maxRetries: self.policy.detailMaxRetries
            ) { source in
                ChapterListBox(chapters: try await source.fetchChapterList(remoteUrl: remoteUrl, languages: languages, limit: limit))
            }
        }
        guard let chapters = box.chapters else { return nil }
        return SourceResponseNormalizer.normalizeChapters(
            chapters,
            sourceId: definition.id,
            sourceLanguage: definition.normalizedLanguage,
            mangaRemoteUrl: remoteUrl
        )
    }

    fileprivate func performChapterSummary(
        definition: SourceDefinition,
        rawSource: MangaSource,
        remoteUrl: String
    ) async throws -> SourceChapterSummary? {
        let rawBox = RawSourceBox(source: rawSource)
        return try await chapterSummaryCoalescer.run(key: "\(definition.id)|summary|\(remoteUrl)") { [self] in
            try await self.executeWithResilience(
                definition: definition,
                initialRawSource: rawBox.source,
                maxRetries: self.policy.detailMaxRetries
            ) { source in
                ChapterSummaryBox(summary: try await source.fetchChapterSummary(remoteUrl: remoteUrl))
            }
        }.summary
    }

    fileprivate func performPages(
        definition: SourceDefinition,
        rawSource: MangaSource,
        chapterRemoteUrl: String,
        mangaRemoteUrl: String
    ) async throws -> [SourcePageItem] {
        let fullKey = "\(definition.id)|pages|\(mangaRemoteUrl)|\(chapterRemoteUrl)"
        let rawBox = RawSourceBox(source: rawSource)
        let pages = try await pagesCoalescer.run(key: fullKey) { [self] in
            try await self.executeWithResilience(
                definition: definition,
                initialRawSource: rawBox.source,
                maxRetries: self.policy.detailMaxRetries
            ) { source in
                try await source.fetchPages(chapterRemoteUrl: chapterRemoteUrl, mangaRemoteUrl: mangaRemoteUrl)
            }
        }
        return SourceResponseNormalizer.normalizePages(pages, defaultReferer: rawSource.imageReferer)
    }

    private func executeWithResilience<T>(
        definition: SourceDefinition,
        initialRawSource: MangaSource,
        maxRetries: Int,
        bypassCircuitBreaker: Bool = false,
        operation: (MangaSource) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()

        if !bypassCircuitBreaker {
            let current = now()
            let currentStatus = status(for: definition.id, now: current)
            switch currentStatus {
            case .blocked:
                throw HTTPError.blocked
            case .circuitOpen(let until):
                throw SourceRouterError.circuitOpen(sourceName: definition.name, until: until)
            case .unknown, .healthy, .degraded:
                break
            }
        }

        let limit = policy.concurrencyLimit(for: definition.tier)
        try await concurrencyGate.acquire(sourceId: definition.id, limit: limit)

        let result: T
        do {
            result = try await executeAttempts(
                definition: definition,
                initialRawSource: initialRawSource,
                maxRetries: maxRetries,
                operation: operation
            )
        } catch {
            await concurrencyGate.release(sourceId: definition.id)
            throw error
        }
        await concurrencyGate.release(sourceId: definition.id)
        return result
    }

    private func executeAttempts<T>(
        definition: SourceDefinition,
        initialRawSource: MangaSource,
        maxRetries: Int,
        operation: (MangaSource) async throws -> T
    ) async throws -> T {
        let candidates = candidateURLs(for: definition, initialRawSource: initialRawSource)
        let start = now()
        var lastError: Error?
        var succeededMirror: String?

        for (candidateIndex, candidateUrl) in candidates.enumerated() {
            let sourceForCandidate: MangaSource
            if candidateIndex == 0 {
                sourceForCandidate = initialRawSource
            } else if let mirrorSource = rawSourceFactory(definition, candidateUrl) {
                sourceForCandidate = mirrorSource
            } else {
                continue
            }

            let attempts = candidateIndex == 0 ? (1 + maxRetries) : 1
            for attempt in 0..<attempts {
                try Task.checkCancellation()
                do {
                    let result = try await operation(sourceForCandidate)
                    if candidateIndex > 0 {
                        succeededMirror = candidateUrl
                    }
                    let latencyMs = max(0, Int(now().timeIntervalSince(start) * 1000))
                    await recordSuccess(
                        sourceId: definition.id,
                        latencyMs: latencyMs,
                        mirrorUrl: succeededMirror,
                        definition: definition
                    )
                    return result
                } catch {
                    if SourceRouterPolicy.isCancellation(error) {
                        throw CancellationError()
                    }
                    lastError = error
                    let hasMoreRetries = attempt + 1 < attempts
                    if hasMoreRetries && SourceRouterPolicy.isRetryable(error) {
                        let delayIndex = min(attempt, policy.retryDelays.count - 1)
                        if delayIndex >= 0, !policy.retryDelays.isEmpty {
                            try await Task.sleep(for: policy.retryDelays[delayIndex])
                        }
                        continue
                    }
                    break
                }
            }

            if let err = lastError, !SourceRouterPolicy.shouldTryMirror(err) {
                break
            }
        }

        let finalError = lastError ?? SourceRouterError.sourceUnavailable(definition.id)
        await recordFailure(sourceId: definition.id, error: finalError)
        throw finalError
    }

    private func candidateURLs(for definition: SourceDefinition, initialRawSource: MangaSource) -> [String] {
        let currentBase = initialRawSource.baseUrl.hasSuffix("/")
            ? String(initialRawSource.baseUrl.dropLast())
            : initialRawSource.baseUrl
        var urls: [String] = []
        var seen = Set<String>()

        func appendUnique(_ raw: String?) {
            guard let raw = raw?.trimmed.nilIfEmpty else { return }
            let clean = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
            if seen.insert(clean).inserted {
                urls.append(clean)
            }
        }

        appendUnique(currentBase)
        appendUnique(definition.normalizedBaseUrl)
        for mirror in definition.mirrors ?? [] {
            appendUnique(mirror)
        }
        return urls.isEmpty ? [definition.normalizedBaseUrl] : urls
    }

    // MARK: - Telemetria de Saúde

    private static func evaluateStatus(_ snapshot: SourceHealthSnapshot?, now: Date) -> SourceStatus {
        guard let snapshot else { return .unknown }
        if let blockedUntil = snapshot.blockedUntil, blockedUntil > now {
            return .blocked(until: blockedUntil)
        }
        if let cooldownUntil = snapshot.cooldownUntil, cooldownUntil > now {
            return .circuitOpen(until: cooldownUntil)
        }
        if snapshot.consecutiveFailures > 0 {
            return .degraded(failures: snapshot.consecutiveFailures)
        }
        if snapshot.totalSuccesses > 0 {
            return .healthy
        }
        return .unknown
    }

    private func recordSuccess(
        sourceId: String,
        latencyMs: Int,
        mirrorUrl: String?,
        definition: SourceDefinition
    ) async {
        let current = now()
        var switchedRaw: MangaSource?
        if let mirrorUrl {
            let needsSwitch = lock.withLock { lockedOverrides[sourceId] == nil }
            if needsSwitch {
                switchedRaw = rawSourceFactory(definition, mirrorUrl)
            }
        }

        let updatedHealth: [String: SourceHealthSnapshot] = lock.withLock {
            var snap = lockedHealth[sourceId] ?? SourceHealthSnapshot()
            snap.consecutiveFailures = 0
            snap.totalSuccesses += 1
            snap.lastSuccessAt = current
            snap.lastError = nil
            snap.blockedUntil = nil
            snap.cooldownUntil = nil
            snap.lastLatencyMs = latencyMs
            if let mirrorUrl, lockedOverrides[sourceId] == nil {
                snap.activeMirrorUrl = mirrorUrl
                if let switchedRaw {
                    rawSourcesById[sourceId] = switchedRaw
                }
            }
            lockedHealth[sourceId] = snap
            return lockedHealth
        }

        persistHealth(updatedHealth)
        await MainActor.run {
            self.healthBySource = updatedHealth
        }
    }

    private func recordFailure(sourceId: String, error: Error) async {
        let current = now()
        let updatedHealth: [String: SourceHealthSnapshot] = lock.withLock {
            var snap = lockedHealth[sourceId] ?? SourceHealthSnapshot()
            snap.consecutiveFailures += 1
            snap.totalFailures += 1
            snap.lastFailureAt = current
            snap.lastError = error.localizedDescription

            if case HTTPError.blocked = error {
                snap.blockedUntil = current.addingTimeInterval(policy.blockedCooldown)
            } else if let cooldown = policy.cooldown(forConsecutiveFailures: snap.consecutiveFailures) {
                snap.cooldownUntil = current.addingTimeInterval(cooldown)
            }
            lockedHealth[sourceId] = snap
            return lockedHealth
        }

        persistHealth(updatedHealth)
        await MainActor.run {
            self.healthBySource = updatedHealth
        }
    }

    private func persistHealth(_ map: [String: SourceHealthSnapshot]) {
        if map.isEmpty {
            defaults.removeObject(forKey: Self.healthStorageKey)
            return
        }
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: Self.healthStorageKey)
        }
    }

    private func persistOverrides(_ map: [String: String]) {
        if map.isEmpty {
            defaults.removeObject(forKey: Self.overridesStorageKey)
            return
        }
        defaults.set(map, forKey: Self.overridesStorageKey)
    }

    private func syncObservableState(
        overrides: [String: String]? = nil,
        health: [String: SourceHealthSnapshot]? = nil
    ) {
        let apply = {
            if let overrides { self.domainOverrides = overrides }
            if let health { self.healthBySource = health }
        }
        if Thread.isMainThread {
            apply()
        } else {
            Task { @MainActor in apply() }
        }
    }
}
