import Foundation
import SwiftData
import BackgroundTasks
import UserNotifications

/// Restrições e agenda da atualização da biblioteca.
@MainActor
@Observable
final class UpdateSettings {
    static let shared = UpdateSettings()

    private let defaults: UserDefaults

    /// Atualização automática a cada N horas (0 = desligada).
    var intervalHours: Int { didSet { defaults.set(intervalHours, forKey: "update_interval_hours"); BackgroundTasks.scheduleLibraryUpdate() } }
    var onlyOnWifi: Bool { didSet { defaults.set(onlyOnWifi, forKey: "update_only_wifi") } }
    var skipCompleted: Bool { didSet { defaults.set(skipCompleted, forKey: "update_skip_completed") } }
    var skipNotStarted: Bool { didSet { defaults.set(skipNotStarted, forKey: "update_skip_not_started") } }
    var skipWithUnread: Bool { didSet { defaults.set(skipWithUnread, forKey: "update_skip_unread") } }
    /// Pula obras cujo próximo capítulo só é esperado mais tarde (previsão de lançamento).
    var skipOutsidePrediction: Bool { didSet { defaults.set(skipOutsidePrediction, forKey: "update_skip_prediction") } }
    /// Obras sem leitura há mais de 30 dias são verificadas no máximo a cada 3 dias.
    var throttleInactive: Bool { didSet { defaults.set(throttleInactive, forKey: "update_throttle_inactive") } }
    var refreshMetadata: Bool { didSet { defaults.set(refreshMetadata, forKey: "update_refresh_metadata") } }
    var notify: Bool { didSet { defaults.set(notify, forKey: "update_notify") } }
    /// Categorias atualizadas (vazio = todas) e categorias nunca atualizadas. "" = Padrão.
    var includedCategories: [String] { didSet { defaults.set(includedCategories, forKey: "update_included_categories") } }
    var excludedCategories: [String] { didSet { defaults.set(excludedCategories, forKey: "update_excluded_categories") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        // 12 h é o padrão do Mihon e faz o aviso de capítulo novo chegar no mesmo dia.
        intervalHours = defaults.object(forKey: "update_interval_hours") as? Int ?? 12
        onlyOnWifi = bool("update_only_wifi", true)
        skipCompleted = bool("update_skip_completed", true)
        skipNotStarted = bool("update_skip_not_started", false)
        skipWithUnread = bool("update_skip_unread", false)
        skipOutsidePrediction = bool("update_skip_prediction", false)
        throttleInactive = bool("update_throttle_inactive", true)
        refreshMetadata = bool("update_refresh_metadata", false)
        notify = bool("update_notify", true)
        includedCategories = defaults.stringArray(forKey: "update_included_categories") ?? []
        excludedCategories = defaults.stringArray(forKey: "update_excluded_categories") ?? []
    }
}

/// Obra que falhou na última atualização.
struct UpdateError: Codable, Identifiable, Hashable {
    let mangaId: String
    let title: String
    let message: String
    var sourceId: String? = nil
    var id: String { sourceId.map { "source|\($0)" } ?? mangaId }
}

/// Atualiza a biblioteca: consulta as fontes de cada obra e salva os capítulos novos
/// (equivalente ao `LibraryUpdateJob` do Mihon).
///
/// A rede, o parsing e a gravação dos capítulos rodam fora da MainActor.
/// A interface recebe apenas o progresso e o resultado de cada obra.
@MainActor
@Observable
final class LibraryUpdater {
    static let shared = LibraryUpdater()

    private(set) var isRunning = false
    private(set) var progress = 0
    private(set) var total = 0
    private(set) var errors: [UpdateError]
    private(set) var lastRun: Date?
    private(set) var lastRecentRun: Date?
    private(set) var lastRecentNewCount = 0

    enum RecentRequest {
        case scheduled, retry, observed([SourceMangaItem])
    }
    /// Capítulos novos encontrados na última atualização.
    private(set) var lastNewCount = 0

    private static let maxConcurrentWorks = 3
    private static let worksPerSave = 3
    /// Intervalo mínimo para verificação automática ao abrir o app ou a aba Novidades.
    static let foregroundInterval: TimeInterval = 5 * 60
    /// Obra "parada": sem leitura (ou, nunca lida, na biblioteca) há mais que isso.
    static let inactiveAfter: TimeInterval = 30 * 86_400
    /// Intervalo mínimo entre verificações completas de uma obra parada.
    static let inactiveInterval: TimeInterval = 3 * 86_400
    private let defaults = UserDefaults.standard
    private var cancelRequested = false
    private var confirmedSignals: [String: [String: LibraryRecentUpdates.Signal]]
    private var reconciliationDates: [String: Date]
    private var pendingRecentItems: [String: SourceMangaItem] = [:]
    private var pendingMangaIds = Set<String>()
    /// Obras atualizadas com sucesso na última rodada: um pedido que chegou durante ela já foi atendido.
    private var refreshedLastRound = Set<String>()
    private var recentDrain: Task<Void, Never>?

    private init() {
        errors = (defaults.data(forKey: "library_update_errors")).flatMap { try? JSONDecoder().decode([UpdateError].self, from: $0) } ?? []
        lastRun = defaults.object(forKey: "library_update_last_run") as? Date
        lastRecentRun = defaults.object(forKey: "library_recent_last_run") as? Date
        lastRecentNewCount = defaults.integer(forKey: "library_recent_new_count")
        confirmedSignals = defaults.data(forKey: "library_recent_signals")
            .flatMap { try? JSONDecoder().decode([String: [String: LibraryRecentUpdates.Signal]].self, from: $0) } ?? [:]
        reconciliationDates = defaults.data(forKey: "library_recent_reconciliation")
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
    }

    /// Obras que entram na categoria/escopo da atualização, sem aplicar filtros de leitura/status.
    static func categoryCandidates(
        _ mangas: [Manga],
        categoryId: String?,
        knownCategories: Set<String>,
        settings: UpdateSettings
    ) -> [Manga] {
        mangas.filter { manga in
            let categories = Set(manga.categoryIds).intersection(knownCategories)
            let effective: Set<String> = categories.isEmpty ? [""] : categories
            if let categoryId {
                return effective.contains(categoryId)
            }
            if !settings.includedCategories.isEmpty && effective.isDisjoint(with: settings.includedCategories) { return false }
            if !effective.isDisjoint(with: settings.excludedCategories) { return false }
            return true
        }
    }

    /// Obras que entram numa atualização, já com as restrições aplicadas.
    static func candidates(
        _ mangas: [Manga],
        categoryId: String?,
        knownCategories: Set<String>,
        settings: UpdateSettings,
        startedIds: Set<String>,
        lastChecked: [String: Date] = [:],
        now: Date = Date()
    ) -> [Manga] {
        categoryCandidates(mangas, categoryId: categoryId, knownCategories: knownCategories, settings: settings).filter { manga in
            // Completas e canceladas (como o "pular obras completas" do Mihon); capítulo novo nelas
            // ainda chega pelos sinais de "Recentes".
            if settings.skipCompleted && (manga.status == 2 || manga.status == 3) { return false }
            if settings.throttleInactive, isInactive(manga, now: now),
               let checked = lastChecked[manga.id], now.timeIntervalSince(checked) < inactiveInterval { return false }
            if settings.skipNotStarted && !startedIds.contains(manga.id) { return false }
            if settings.skipWithUnread && manga.unreadCount > 0 { return false }
            // Previsão: só pula se o próximo capítulo é esperado daqui a mais de um dia.
            if settings.skipOutsidePrediction, let next = manga.nextUpdateAt, next > now.addingTimeInterval(86_400) { return false }
            return true
        }
    }

    /// Sem leitura há mais de `inactiveAfter` (nunca lida: conta desde que entrou na biblioteca).
    static func isInactive(_ manga: Manga, now: Date) -> Bool {
        guard let reference = manga.lastReadAt ?? manga.favoriteAt else { return false }
        return now.timeIntervalSince(reference) > inactiveAfter
    }

    /// Pedidos de obras específicas que ainda faltam depois de uma rodada.
    static func pendingAfterRound(_ pending: Set<String>, refreshed: Set<String>) -> Set<String> {
        pending.subtracting(refreshed)
    }

    /// Referências completas elegíveis para detecção por sinal de `Recentes` (sem teto de 4).
    static func signalReferences(
        for mangas: [Manga],
        filter: LanguageFilter
    ) -> (references: [String: Set<String>], eligibleSources: Set<String>) {
        var references: [String: Set<String>] = [:]
        var eligibleSources = Set<String>()
        for manga in mangas {
            let work = UnifiedWork(libraryManga: manga)
            let refs = WorkLoader.refsToLoad(
                work: work,
                filter: filter,
                preferredLanguage: manga.preferredLanguage,
                preferredSourceId: manga.preferredSourceId,
                maxRefs: nil
            )
            references[manga.id] = Set(refs.map(\.id)).union([manga.id])
            eligibleSources.formUnion(refs.map(\.sourceId))
            if !work.refs.contains(where: { $0.id == manga.id }) {
                eligibleSources.insert(manga.sourceId)
            }
        }
        return (references, eligibleSources)
    }

    /// Interrompe a atualização em andamento (o botão "Parar" da barra de progresso).
    func cancel() {
        cancelRequested = true
    }

    func checkRecentIfNeeded(context: ModelContext) async {
        let hours = UpdateSettings.shared.intervalHours
        guard hours > 0, !isRunning else { return }
        if let lastRecentRun, Date().timeIntervalSince(lastRecentRun) < Double(hours) * 3_600 { return }
        await update(categoryId: nil, context: context, automatic: true, recent: .scheduled)
    }

    func checkRecentOnOpen(context: ModelContext) async {
        let hours = UpdateSettings.shared.intervalHours
        guard hours > 0, !isRunning else { return }
        if let lastRecentRun, Date().timeIntervalSince(lastRecentRun) < Self.foregroundInterval { return }
        await update(categoryId: nil, context: context, automatic: true, recent: .scheduled)
    }

    func observeRecent(_ items: [SourceMangaItem], context: ModelContext) {
        for item in items where LibraryRecentUpdates.Signal(item) != nil {
            if let previous = pendingRecentItems[item.id]?.latestChapterDate,
               let incoming = item.latestChapterDate, incoming < previous { continue }
            pendingRecentItems[item.id] = item
        }
        scheduleRecentDrain(context: context)
    }

    private func scheduleRecentDrain(context: ModelContext) {
        guard !isRunning, recentDrain == nil, !pendingRecentItems.isEmpty else { return }
        recentDrain = Task {
            try? await Task.sleep(for: .milliseconds(100))
            recentDrain = nil
            guard !isRunning else { return }
            let items = Array(pendingRecentItems.values)
            pendingRecentItems.removeAll(keepingCapacity: true)
            await update(categoryId: nil, context: context, automatic: false, recent: .observed(items))
        }
    }

    private func schedulePendingWork(context: ModelContext) {
        guard !isRunning else { return }
        let ids = Self.pendingAfterRound(pendingMangaIds, refreshed: refreshedLastRound)
        pendingMangaIds.removeAll(keepingCapacity: true)
        refreshedLastRound.removeAll()
        if !ids.isEmpty {
            Task { @MainActor in
                await self.update(categoryId: nil, context: context, mangaIds: ids)
            }
            return
        }
        scheduleRecentDrain(context: context)
    }

    /// Atualiza a biblioteca (ou uma categoria, ou obras específicas). Devolve quantos capítulos novos achou.
    @discardableResult
    func update(
        categoryId: String?, context: ModelContext, mangaIds: Set<String>? = nil,
        automatic: Bool = false, recent: RecentRequest? = nil
    ) async -> Int {
        let mode = Self.cacheMode(mangaIds: mangaIds, automatic: automatic, recent: recent)
        return await HTTPClient.$cacheMode.withValue(mode) {
            await performUpdate(categoryId: categoryId, context: context, mangaIds: mangaIds, automatic: automatic, recent: recent)
        }
    }

    /// A atualização automática e a das obras recém-adicionadas aproveitam a janela curta do
    /// cache HTTP. A manual (botão, puxar para atualizar, tentar de novo) e a disparada por um
    /// sinal de capítulo novo visto no catálogo sempre perguntam ao servidor (304 se nada mudou),
    /// para nunca esconder um capítulo novo atrás do cache.
    nonisolated static func cacheMode(mangaIds: Set<String>?, automatic: Bool, recent: RecentRequest?) -> HTTPCacheMode {
        if case .observed = recent { return .revalidate }
        if automatic || mangaIds != nil { return .normal }
        return .revalidate
    }

    private func performUpdate(
        categoryId: String?, context: ModelContext, mangaIds: Set<String>?,
        automatic: Bool, recent: RecentRequest?
    ) async -> Int {
        if isRunning {
            if let mangaIds { pendingMangaIds.formUnion(mangaIds) }
            return 0
        }
        let settings = UpdateSettings.shared
        let isObserved: Bool
        if case .observed = recent { isObserved = true } else { isObserved = false }
        if automatic && !isObserved && settings.onlyOnWifi && !NetworkMonitor.shared.isOnWifi { return 0 }

        let diagnostics = OperationalDiagnostics.shared
        let operation = diagnostics.begin("library_refresh", screen: "updates")
        var result: DiagnosticEvent.Result = .cancelled
        defer { diagnostics.end(operation, result) }

        let favorites: [Manga]
        do {
            favorites = try context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.isFavorite == true }))
        } catch {
            errors.removeAll { $0.mangaId == "library-read" }
            errors.append(UpdateError(mangaId: "library-read", title: "Biblioteca", message: error.localizedDescription))
            result = .failure
            return 0
        }
        let now = Date()
        var list: [Manga]
        var reconcileList: [Manga] = []
        var signalList: [Manga] = []
        if let mangaIds {
            list = favorites.filter { mangaIds.contains($0.id) }
        } else {
            let categories = Set(((try? context.fetch(FetchDescriptor<MangaCategory>())) ?? []).map(\.id))
            let started: Set<String>
            if settings.skipNotStarted {
                var descriptor = FetchDescriptor<Chapter>(predicate: #Predicate { $0.isRead || $0.lastPageRead > 0 })
                descriptor.propertiesToFetch = [\.mangaId]
                started = Set(((try? context.fetch(descriptor)) ?? []).map(\.mangaId))
            } else {
                started = []
            }
            reconcileList = Self.candidates(favorites, categoryId: categoryId, knownCategories: categories, settings: settings,
                                            startedIds: started, lastChecked: automatic ? reconciliationDates : [:], now: now)
            if isObserved {
                signalList = favorites
            } else if recent != nil {
                signalList = Self.categoryCandidates(favorites, categoryId: categoryId, knownCategories: categories, settings: settings)
            }
            list = reconcileList
        }
        var uniqueMangas: [Manga] = []
        var seenMangaIds = Set<String>()
        for manga in (recent != nil ? (signalList + reconcileList) : list) where seenMangaIds.insert(manga.id).inserted {
            uniqueMangas.append(manga)
        }
        var signalsByWork: [String: [String: LibraryRecentUpdates.Signal]] = [:]
        var sourceErrors: [UpdateError] = []
        var checkedSources = Set<String>()
        var eligibleSources = Set<String>()
        var fullChecks = Set<String>()
        let lastReadSources = Self.lastReadSources(context: context, mangaIds: Set(uniqueMangas.filter { $0.preferredSourceId == nil }.map(\.id)))
        let initialSnapshots = Dictionary(uniqueKeysWithValues: uniqueMangas.map {
            ($0.id, UpdateSnapshot(manga: $0, lastReadSourceId: lastReadSources[$0.id]))
        })
        if let recent {
            let signalData = Self.signalReferences(for: signalList, filter: Preferences.languageFilter)
            let references = signalData.references
            eligibleSources = signalData.eligibleSources
            let items: [SourceMangaItem]
            var retryWorks = Set<String>()
            var shouldReconcile = false
            switch recent {
            case .observed(let observed):
                items = observed
            case .scheduled, .retry:
                if case .retry = recent {
                    checkedSources = Set(errors.compactMap(\.sourceId)).intersection(eligibleSources)
                    retryWorks = Set(errors.filter { $0.sourceId == nil }.map(\.mangaId))
                } else {
                    checkedSources = eligibleSources
                    shouldReconcile = true
                }
                isRunning = true
                cancelRequested = false
                progress = 0
                total = 0
                let discovery = await LibraryRecentUpdates.discover(checkedSources.sorted(), since: lastRecentRun)
                items = discovery.flatMap(\.items)
                sourceErrors = discovery.compactMap { outcome in
                    guard let failure = outcome.failure else { return nil }
                    return UpdateError(mangaId: "", title: outcome.sourceName, message: failure, sourceId: outcome.sourceID)
                }
                if cancelRequested || Task.isCancelled {
                    isRunning = false
                    schedulePendingWork(context: context)
                    return 0
                }
            }
            let initialDate = defaults.object(forKey: "library_recent_initial_date") as? Date ?? now
            if shouldReconcile { defaults.set(initialDate, forKey: "library_recent_initial_date") }
            let effectiveConfirmed = confirmedSignals.filter { id, _ in
                initialSnapshots[id]?.hasSyncedChapters == true
            }
            let plan = LibraryRecentUpdates.plan(
                references: references, items: items, confirmed: effectiveConfirmed,
                reconciliationDates: reconciliationDates, initialDate: initialDate, reconcile: false, now: now
            )
            signalsByWork = plan.signalsByWork
            var reconcile = Set<String>()
            if shouldReconcile {
                let reconcileRefs = Dictionary(uniqueKeysWithValues: reconcileList.compactMap { manga -> (String, Set<String>)? in
                    guard let refs = references[manga.id] else { return nil }
                    return (manga.id, refs)
                })
                let reconcilePlan = LibraryRecentUpdates.plan(
                    references: reconcileRefs, items: items, confirmed: effectiveConfirmed,
                    reconciliationDates: reconciliationDates, initialDate: initialDate, reconcile: true, now: now
                )
                reconcile = reconcilePlan.reconcile
                let unsynced = reconcileList
                    .filter { manga in
                        initialSnapshots[manga.id]?.hasSyncedChapters == false
                            && signalsByWork[manga.id] == nil
                            && !reconcile.contains(manga.id)
                            && reconciliationDates[manga.id] == nil
                    }
                    .sorted { $0.id < $1.id }
                    .prefix(4)
                    .map(\.id)
                reconcile.formUnion(unsynced)
            }
            fullChecks = reconcile.union(retryWorks)
            list = uniqueMangas.filter { signalsByWork[$0.id] != nil || fullChecks.contains($0.id) }
            if case .observed = recent, list.isEmpty {
                result = .empty
                return 0
            }
        }

        // Agrupa as consultas por fonte, com ordem estável por título.
        var perSource: [String: Int] = [:]
        for manga in list { perSource[manga.sourceId, default: 0] += 1 }
        list.sort { (perSource[$0.sourceId] ?? 0, $1.title) > (perSource[$1.sourceId] ?? 0, $0.title) }

        isRunning = true
        cancelRequested = false
        progress = 0
        total = list.count
        defer {
            isRunning = false
            schedulePendingWork(context: context)
        }
        if recent != nil {
            let eligible = Set(initialSnapshots.keys)
            errors.removeAll { error in
                if let sourceId = error.sourceId { return checkedSources.contains(sourceId) || !eligibleSources.contains(sourceId) }
                return !eligible.contains(error.mangaId)
            }
            errors.append(contentsOf: sourceErrors)
        } else if let mangaIds {
            errors.removeAll { $0.sourceId == nil && mangaIds.contains($0.mangaId) }
        } else {
            errors.removeAll { $0.sourceId == nil }
        }
        let container = context.container
        let refreshMetadata = settings.refreshMetadata
        let listStates = await Self.chapterListStates(container: container, mangaIds: list.map(\.id))
        var snapshots = list.compactMap { manga -> UpdateSnapshot? in
            guard var snapshot = initialSnapshots[manga.id] else { return nil }
            snapshot.signals = signalsByWork[manga.id] ?? [:]
            snapshot.reconcileAllSources = fullChecks.contains(manga.id)
            let scope = Self.fetchScope(
                listState: listStates[manga.id] ?? .synced, hasSignals: !snapshot.signals.isEmpty,
                isFullCheck: fullChecks.contains(manga.id), isRecentRound: recent != nil, refreshMetadata: refreshMetadata
            )
            if !snapshot.signals.isEmpty, !fullChecks.contains(manga.id) {
                if snapshot.signals[snapshot.id] != nil,
                   !snapshot.work.refs.contains(where: { $0.id == snapshot.id }) {
                    snapshot.work.refs.append(WorkSourceRef(
                        sourceId: manga.sourceId,
                        sourceName: SourceRouter.shared.sourceName(id: manga.sourceId),
                        remoteUrl: manga.remoteUrl,
                        title: manga.title,
                        coverUrl: manga.coverUrl,
                        languages: []
                    ))
                }
                if scope == .signalsOnly {
                    snapshot.work.refs.removeAll { snapshot.signals[$0.id] == nil }
                    snapshot.signalsOnly = true
                }
            }
            if scope == .deferrable { snapshot.deferListSince = manga.favoriteAt }
            return snapshot
        }
        let languages = Dictionary(uniqueKeysWithValues: snapshots.filter(\.hasSyncedChapters).map {
            ($0.id, $0.preferredLanguage)
        })
        let knownUploads = await Self.latestKnownUploads(container: container, languages: languages)
        for index in snapshots.indices {
            snapshots[index].latestKnownUploads = knownUploads[snapshots[index].id] ?? [:]
        }
        let filter = Preferences.languageFilter
        // Uma referência compartilhada por duas obras só vai para a rede uma vez nesta rodada.
        let round = LibraryChapterRefresh.Round()
        var refreshed = Set<String>()
        var newByTitle: [(String, Int)] = []
        var newChapters: [String: [SourceChapterItem]] = [:]
        var batch: [FetchedWork] = []
        var failedWorkCount = sourceErrors.count

        func flushBatch() async {
            guard !batch.isEmpty else { return }
            let works = batch
            batch.removeAll(keepingCapacity: true)
            let results = await Self.persist(
                works.map { (mangaId: $0.snapshot.id, state: $0.state) },
                container: container,
                now: now,
                refreshMetadata: refreshMetadata,
                filter: filter
            )
            var batchErrors: [UpdateError] = []
            for (work, result) in zip(works, results) {
                let mangaId = work.snapshot.id
                switch result {
                case .success(let chapters):
                    if work.state.failures.isEmpty && !work.snapshot.signalsOnly {
                        refreshed.insert(mangaId)
                        reconciliationDates[mangaId] = now
                    }
                    let signals = work.snapshot.signals
                    for (ref, signal) in signals where work.confirmedReferences.contains(ref) {
                        confirmedSignals[mangaId, default: [:]][ref] = signal
                    }
                    // O capítulo mais novo visto ao adiar a lista já é conhecido: se "Recentes" o
                    // mostrar de novo, não é novidade.
                    if let deferred = work.state.deferredList, let signal = LibraryRecentUpdates.Signal(deferred.summary) {
                        confirmedSignals[mangaId, default: [:]][deferred.refId] = signal
                    }
                    if let issue = work.state.failures.first {
                        batchErrors.append(UpdateError(mangaId: mangaId, title: work.snapshot.title, message: issue))
                    } else if !Set(signals.keys).isSubset(of: work.confirmedReferences) {
                        batchErrors.append(UpdateError(mangaId: mangaId, title: work.snapshot.title, message: "Não foi possível confirmar os capítulos mais recentes"))
                    }
                    if !chapters.isEmpty {
                        newByTitle.append((work.snapshot.title, chapters.count))
                        newChapters[work.snapshot.id] = chapters
                    }
                case .failure(let error):
                    batchErrors.append(UpdateError(mangaId: work.snapshot.id, title: work.snapshot.title, message: error.message))
                }
            }
            let finishedIDs = Set(works.map(\.snapshot.id))
            errors.removeAll { $0.sourceId == nil && finishedIDs.contains($0.mangaId) }
            failedWorkCount += batchErrors.count
            if !batchErrors.isEmpty { errors.append(contentsOf: batchErrors) }
            progress += works.count
        }

        var iterator = snapshots.makeIterator()
        await withTaskGroup(of: FetchedWork?.self) { group in
            for _ in 0..<Self.maxConcurrentWorks {
                guard let snapshot = iterator.next() else { break }
                group.addTask { await Self.fetch(snapshot, refreshMetadata: refreshMetadata, filter: filter, round: round) }
            }
            while let fetched = await group.next() {
                if cancelRequested || Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let fetched { batch.append(fetched) }
                if let snapshot = iterator.next() {
                    group.addTask { await Self.fetch(snapshot, refreshMetadata: refreshMetadata, filter: filter, round: round) }
                }
                if batch.count == Self.worksPerSave { await flushBatch() }
                if cancelRequested || Task.isCancelled {
                    group.cancelAll()
                    break
                }
            }
            if !cancelRequested && !Task.isCancelled { await flushBatch() }
        }

        refreshedLastRound = refreshed
        let favoriteIDs = Set(favorites.map(\.id))
        confirmedSignals = confirmedSignals.filter { favoriteIDs.contains($0.key) }
        reconciliationDates = reconciliationDates.filter { favoriteIDs.contains($0.key) }
        defaults.set(try? JSONEncoder().encode(confirmedSignals), forKey: "library_recent_signals")
        defaults.set(try? JSONEncoder().encode(reconciliationDates), forKey: "library_recent_reconciliation")
        let newCount = newByTitle.reduce(0) { $0 + $1.1 }

        guard !cancelRequested && !Task.isCancelled else {
            lastNewCount = 0
            return 0
        }

        for manga in list {
            if let new = newChapters[manga.id] { AutoDownloader.downloadNewChapters(new, manga: manga) }
        }
        lastRun = now
        defaults.set(now, forKey: "library_update_last_run")
        defaults.set(try? JSONEncoder().encode(errors), forKey: "library_update_errors")
        lastNewCount = newCount
        if let recent {
            switch recent {
            case .scheduled, .retry:
                lastRecentRun = now
                defaults.set(now, forKey: "library_recent_last_run")
                lastRecentNewCount = newCount
            case .observed:
                if newCount > 0 { lastRecentNewCount = newCount }
            }
            defaults.set(lastRecentNewCount, forKey: "library_recent_new_count")
        }

        if newCount > 0, settings.notify {
            await UpdateNotifier.notify(newChapters: newCount, titles: newByTitle.map(\.0))
        }
        result = failedWorkCount > 0 ? .failure : (list.isEmpty ? .empty : .success)
        return newCount
    }

    struct UpdateFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Grava o lote numa única transação em segundo plano para publicar uma mudança no SwiftData.
    nonisolated static func persist(
        _ works: [(mangaId: String, state: WorkLoadState)],
        container: ModelContainer,
        now: Date,
        refreshMetadata: Bool,
        filter: LanguageFilter
    ) async -> [Result<[SourceChapterItem], UpdateFailure>] {
        await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let results: [Result<[SourceChapterItem], UpdateFailure>] = works.map { work in
                do {
                    return .success(try apply(work.state, mangaId: work.mangaId, context: context, now: now,
                                              refreshMetadata: refreshMetadata, filter: filter))
                } catch {
                    return .failure(UpdateFailure(message: error.localizedDescription))
                }
            }
            do {
                if context.hasChanges { try context.save() }
                return results
            } catch {
                let failure = UpdateFailure(message: error.localizedDescription)
                return results.map { result in result.flatMap { _ in .failure(failure) } }
            }
        }.value
    }

    nonisolated private static func apply(
        _ state: WorkLoadState,
        mangaId: String,
        context: ModelContext,
        now: Date,
        refreshMetadata: Bool,
        filter: LanguageFilter
    ) throws -> [SourceChapterItem] {
        if state.isAdult { return [] }
        if state.chapters.isEmpty, let deferred = state.deferredList {
            var descriptor = FetchDescriptor<Manga>(predicate: #Predicate { $0.id == mangaId && $0.isFavorite })
            descriptor.fetchLimit = 1
            if let manga = try context.fetch(descriptor).first, !ContentFilter.isAdult(genres: manga.genres) {
                try ChapterStore.markListPending(deferred.summary, manga: manga, context: context)
            }
            return []
        }
        guard !state.chapters.isEmpty else {
            throw UpdateFailure(message: state.failures.first ?? "Nenhum capítulo encontrado")
        }
        var descriptor = FetchDescriptor<Manga>(predicate: #Predicate { $0.id == mangaId && $0.isFavorite })
        descriptor.fetchLimit = 1
        guard let manga = try context.fetch(descriptor).first else { return [] }
        if ContentFilter.isAdult(genres: manga.genres) { return [] }

        let excluded = Set(manga.excludedScanlators)
        var fetched = state.chapters
        if !state.partialRefs.isEmpty {
            // Listas só com os mais recentes: mantém a ordem já salva de cada fonte.
            let existing = try context.fetch(FetchDescriptor<Chapter>(predicate: #Predicate { $0.mangaId == mangaId }))
            var aligned: [SourceChapterItem] = []
            var byRef: [String: [SourceChapterItem]] = [:]
            var order: [String] = []
            for chapter in fetched {
                let ref = "\(chapter.sourceId):\(chapter.mangaRemoteUrl)"
                if byRef[ref] == nil { order.append(ref) }
                byRef[ref, default: []].append(chapter)
            }
            for ref in order {
                let list = byRef[ref] ?? []
                guard state.partialRefs.contains(ref) else { aligned += list; continue }
                aligned += ChapterStore.alignPartialOrder(list, existing: existing.filter { chapter in
                    guard let sourceId = chapter.sourceId, let remoteUrl = chapter.mangaRemoteUrl else { return false }
                    return "\(sourceId):\(remoteUrl)" == ref
                })
            }
            fetched = aligned
        }
        let visible = fetched.filter { !ScanlatorFilter.isExcluded($0, excluded: excluded) }
        let byLanguage = SourceAggregator.shared.chaptersByLanguage(visible, preferredSourceId: manga.preferredSourceId)
        let newIds = try ChapterStore.mergeChapters(byLanguage, manga: manga, context: context, now: now)

        if refreshMetadata, let detail = state.mergedDetail(filter: filter) {
            if let desc = detail.description, !desc.isEmpty, manga.desc != desc { manga.desc = desc }
            if detail.status != 0, manga.status != detail.status { manga.status = detail.status }
            if !detail.genres.isEmpty, manga.genres != detail.genres { manga.genres = detail.genres }
            if let cover = state.work.coverUrl ?? detail.coverUrl, manga.customCoverPath == nil, manga.coverUrl != cover {
                manga.coverUrl = cover
            }
        }

        guard let language = Self.language(for: manga, in: byLanguage, filter: filter) else { return [] }
        let chapters = (byLanguage[language] ?? []).filter {
            newIds.contains(Chapter.storageId(mangaId: mangaId, sourceId: $0.sourceId, remoteUrl: $0.remoteUrl))
        }
        return chapters
    }

    /// Com idioma escolhido, só avisa a respeito dele. Sem escolha, usa o filtro ou a maior lista.
    nonisolated private static func language(for manga: Manga, in byLanguage: [String: [SourceChapterItem]], filter: LanguageFilter) -> String? {
        func match(_ code: String) -> String? {
            byLanguage.keys.first { LanguageCode.base($0) == LanguageCode.base(code) }
        }
        if let preferred = manga.preferredLanguage {
            return match(preferred) ?? (byLanguage["all"] != nil ? "all" : nil)
        }
        for candidate in filter.preferredLanguages {
            if let key = match(candidate) { return key }
        }
        return byLanguage.max { $0.value.count < $1.value.count }?.key ?? "all"
    }

    /// Datas salvas da mesma referência e idioma que a atualização vai consultar.
    nonisolated static func latestKnownUploads(container: ModelContainer, languages: [String: String?]) async -> [String: [String: Date]] {
        guard !languages.isEmpty else { return [:] }
        return await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            var result: [String: [String: Date]] = [:]
            for (mangaId, preferredLanguage) in languages {
                var descriptor = FetchDescriptor<Chapter>(predicate: #Predicate {
                    $0.mangaId == mangaId && $0.dateFetch != nil
                })
                descriptor.propertiesToFetch = [\.sourceId, \.mangaRemoteUrl, \.language, \.uploadDate]
                var dates: [String: Date] = [:]
                for chapter in (try? context.fetch(descriptor)) ?? [] {
                    guard let sourceId = chapter.sourceId, !sourceId.isEmpty,
                          let remoteUrl = chapter.mangaRemoteUrl, !remoteUrl.isEmpty,
                          let date = chapter.uploadDate else { continue }
                    if let preferredLanguage {
                        guard let language = chapter.language,
                              LanguageCode.base(language) == LanguageCode.base(preferredLanguage) else { continue }
                    }
                    let ref = "\(sourceId):\(remoteUrl)"
                    dates[ref] = max(dates[ref] ?? .distantPast, date)
                }
                result[mangaId] = dates
            }
            return result
        }.value
    }

    /// O que o banco já tem da lista de capítulos de uma obra.
    enum ChapterListState: Sendable {
        /// Nenhum registro de capítulo.
        case untouched
        /// Só progresso de leitura avulso (capítulo aberto sem a lista ter sido salva).
        case progressOnly
        /// Lista sincronizada com a fonte.
        case synced
    }

    enum FetchScope: Sendable {
        /// Fonte principal e as sinalizadas, com a lista completa quando não há uma salva.
        case regular
        /// Só as fontes em que "Recentes" apontou capítulo novo.
        case signalsOnly
        /// A lista inicial pode esperar o uso, se nada foi lançado desde que a obra entrou.
        case deferrable
    }

    /// Quanto consultar de uma obra. Consultar só a fonte sinalizada exige uma lista salva: sem ela,
    /// os capítulos dessa fonte virariam a lista da obra e esconderiam os da principal.
    nonisolated static func fetchScope(
        listState: ChapterListState, hasSignals: Bool, isFullCheck: Bool, isRecentRound: Bool, refreshMetadata: Bool
    ) -> FetchScope {
        if hasSignals { return listState == .synced && !isFullCheck ? .signalsOnly : .regular }
        return listState == .untouched && !isFullCheck && !isRecentRound && !refreshMetadata ? .deferrable : .regular
    }

    nonisolated static func chapterListStates(container: ModelContainer, mangaIds: [String]) async -> [String: ChapterListState] {
        guard !mangaIds.isEmpty else { return [:] }
        return await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            var result: [String: ChapterListState] = [:]
            for mangaId in mangaIds {
                var synced = FetchDescriptor<Chapter>(predicate: #Predicate { $0.mangaId == mangaId && $0.dateFetch != nil })
                synced.fetchLimit = 1
                var any = FetchDescriptor<Chapter>(predicate: #Predicate { $0.mangaId == mangaId })
                any.fetchLimit = 1
                // Falha de leitura conta como "sincronizada": nunca adia a lista sem ter certeza.
                if (try? context.fetchCount(synced)) != 0 {
                    result[mangaId] = .synced
                } else {
                    result[mangaId] = (try? context.fetchCount(any)) == 0 ? .untouched : .progressOnly
                }
            }
            return result
        }.value
    }

    /// Baixa e salva agora a lista completa das obras que ainda não têm uma. Chamar antes de
    /// qualquer ação que use a lista salva (continuar lendo, marcar tudo como lido, baixar não lidos).
    /// - Returns: obras cuja lista não pôde ser carregada.
    static func loadMissingChapterLists(
        _ mangas: [Manga],
        context: ModelContext,
        sources: @escaping LibraryChapterRefresh.SourceLookup = { SourceRouter.shared.getSource(id: $0) }
    ) async -> Set<String> {
        let container = context.container
        let states = await chapterListStates(container: container, mangaIds: mangas.map(\.id))
        let missing = mangas.filter { states[$0.id] != .synced }
        guard !missing.isEmpty else { return [] }
        let filter = Preferences.languageFilter
        let round = LibraryChapterRefresh.Round()
        let lastRead = lastReadSources(context: context, mangaIds: Set(missing.filter { $0.preferredSourceId == nil }.map(\.id)))
        let snapshots = missing.map { UpdateSnapshot(manga: $0, lastReadSourceId: lastRead[$0.id]) }
        var failed = Set<String>()
        for start in stride(from: 0, to: snapshots.count, by: maxConcurrentWorks) {
            let slice = snapshots[start..<min(start + maxConcurrentWorks, snapshots.count)]
            let fetched = await withTaskGroup(of: FetchedWork?.self) { group in
                for snapshot in slice {
                    group.addTask { await fetch(snapshot, refreshMetadata: false, filter: filter, round: round, sources: sources) }
                }
                var works: [FetchedWork] = []
                for await work in group { if let work { works.append(work) } }
                return works
            }
            let results = await persist(
                fetched.map { (mangaId: $0.snapshot.id, state: $0.state) },
                container: container, now: Date(), refreshMetadata: false, filter: filter
            )
            failed.formUnion(Set(slice.map(\.id)).subtracting(fetched.map(\.snapshot.id)))
            for (work, result) in zip(fetched, results) {
                if case .failure = result { failed.insert(work.snapshot.id) }
            }
        }
        return failed
    }

    /// Fonte do capítulo lido por último em cada obra (para obras sem fonte preferida).
    private static func lastReadSources(context: ModelContext, mangaIds: Set<String>) -> [String: String] {
        guard !mangaIds.isEmpty else { return [:] }
        var descriptor = FetchDescriptor<HistoryEntry>(sortBy: [SortDescriptor(\.readAt, order: .reverse)])
        descriptor.propertiesToFetch = [\.mangaId, \.sourceId, \.readAt]
        // As leituras mais recentes bastam; obra lida só há muito tempo fica com a ordem padrão.
        descriptor.fetchLimit = 2_000
        var result: [String: String] = [:]
        for entry in (try? context.fetch(descriptor)) ?? [] where mangaIds.contains(entry.mangaId) && result[entry.mangaId] == nil {
            if let sourceId = entry.sourceId, !sourceId.isEmpty { result[entry.mangaId] = sourceId }
        }
        return result
    }

    // MARK: - Rede fora da MainActor

    private struct UpdateSnapshot: Sendable {
        let id: String
        let title: String
        var work: UnifiedWork
        let preferredLanguage: String?
        let preferredSourceId: String?
        let hasSyncedChapters: Bool
        let excludedScanlators: Set<String>
        var latestKnownUploads: [String: Date] = [:]
        var signals: [String: LibraryRecentUpdates.Signal] = [:]
        /// Só as referências sinalizadas por "Recentes" (sem verificação completa).
        var signalsOnly = false
        var reconcileAllSources = false
        var deferListSince: Date?

        @MainActor
        init(manga: Manga, lastReadSourceId: String? = nil) {
            id = manga.id
            title = manga.title
            work = UnifiedWork(libraryManga: manga)
            preferredLanguage = manga.preferredLanguage
            preferredSourceId = manga.preferredSourceId ?? lastReadSourceId
            hasSyncedChapters = manga.chapterCount > 0
            excludedScanlators = Set(manga.excludedScanlators)
        }
    }

    private struct FetchedWork: Sendable {
        let snapshot: UpdateSnapshot
        let state: WorkLoadState
        let confirmedReferences: Set<String>
    }

    private nonisolated static func fetch(
        _ snapshot: UpdateSnapshot,
        refreshMetadata: Bool,
        filter: LanguageFilter,
        round: LibraryChapterRefresh.Round,
        sources: @escaping LibraryChapterRefresh.SourceLookup = { SourceRouter.shared.getSource(id: $0) }
    ) async -> FetchedWork? {
        guard !Task.isCancelled else { return nil }
        let request = LibraryChapterRefresh.Request(
            work: snapshot.work,
            preferredLanguage: snapshot.preferredLanguage,
            preferredSourceId: snapshot.preferredSourceId,
            signals: snapshot.signals,
            signalsOnly: snapshot.signalsOnly,
            latestKnownUploads: snapshot.latestKnownUploads,
            needsDetail: refreshMetadata,
            excludedScanlators: snapshot.excludedScanlators,
            reconcileAllSources: snapshot.reconcileAllSources,
            deferListSince: snapshot.deferListSince
        )
        let state = await LibraryChapterRefresh.load(request, filter: filter, round: round, sources: sources)
        let confirmed = snapshot.signals.filter { ref, signal in
            let chapters = state.chapters.filter { "\($0.sourceId):\($0.mangaRemoteUrl)" == ref }
            return signal.matches(chapters)
        }
        return FetchedWork(snapshot: snapshot, state: state, confirmedReferences: Set(confirmed.keys))
    }
}

/// Avisos de capítulos novos.
enum UpdateNotifier {
    static let categoryId = "library-update"

    /// Pede a permissão na primeira vez; depois devolve o estado atual.
    /// Antes só era pedida quando a pessoa tocava em "Atualizar" — quem só usava a atualização
    /// automática nunca via um aviso.
    @discardableResult
    static func ensurePermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            return await requestPermission()
        @unknown default:
            return false
        }
    }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])) ?? false
    }

    static func notify(newChapters: Int, titles: [String]) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
            || settings.authorizationStatus == .ephemeral else { return }

        let content = UNMutableNotificationContent()
        let works = titles.count
        content.title = newChapters == 1 ? "1 capítulo novo" : "\(newChapters) capítulos novos"
        content.body = works == 1 ? titles[0] : "Em \(works) obras: " + titles.prefix(4).joined(separator: ", ") + (works > 4 ? "…" : "")
        content.sound = .default
        content.badge = NSNumber(value: newChapters)
        content.categoryIdentifier = categoryId
        content.userInfo = ["tab": "updates"]
        let request = UNNotificationRequest(
            identifier: "library-update-\(Date().timeIntervalSince1970)",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    /// A bolinha com o número de novidades some quando a pessoa abre a aba.
    static func clearBadge() {
        UNUserNotificationCenter.current().setBadgeCount(0)
    }

    static func setBadge(_ count: Int) {
        UNUserNotificationCenter.current().setBadgeCount(max(0, count))
    }
}

/// Tarefas em segundo plano. O iOS decide quando rodar: é "melhor esforço".
enum BackgroundTasks {
    static let libraryUpdateId = "com.lucadias.MihonReader.library-update"
    static let backupId = "com.lucadias.MihonReader.backup"

    @MainActor
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: libraryUpdateId, using: nil) { task in
            Task { @MainActor in handleLibraryUpdate(task) }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: backupId, using: nil) { task in
            Task { @MainActor in handleBackup(task) }
        }
    }

    @MainActor
    static func scheduleBackup() {
        let hours = BackupSettings.shared.intervalHours
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: backupId)
        guard hours > 0 else { return }
        let request = BGProcessingTaskRequest(identifier: backupId)
        request.earliestBeginDate = (BackupSettings.shared.lastAutomatic ?? Date()).addingTimeInterval(Double(hours) * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor
    private static func handleBackup(_ task: BGTask) {
        guard let container = AppStore.container else { task.setTaskCompleted(success: false); return }
        let ok = (try? BackupManager.writeAutomaticBackup(context: ModelContext(container))) != nil
        scheduleBackup()
        task.setTaskCompleted(success: ok)
    }

    @MainActor
    static func scheduleLibraryUpdate() {
        let hours = UpdateSettings.shared.intervalHours
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: libraryUpdateId)
        guard hours > 0 else { return }
        let request = BGAppRefreshTaskRequest(identifier: libraryUpdateId)
        request.earliestBeginDate = Date().addingTimeInterval(Double(hours) * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor
    private static func handleLibraryUpdate(_ task: BGTask) {
        scheduleLibraryUpdate()
        guard let container = AppStore.container else { task.setTaskCompleted(success: false); return }
        let work = Task { @MainActor in
            await LibraryUpdater.shared.checkRecentIfNeeded(context: ModelContext(container))
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }

    /// Se o iOS não rodou a atualização no prazo, roda ao abrir o app.
    @MainActor
    static func catchUpIfNeeded(context: ModelContext) {
        let hours = UpdateSettings.shared.intervalHours
        guard hours > 0 else { return }
        Task { await LibraryUpdater.shared.checkRecentOnOpen(context: context) }
        let backupHours = BackupSettings.shared.intervalHours
        if backupHours > 0, Date().timeIntervalSince(BackupSettings.shared.lastAutomatic ?? .distantPast) > Double(backupHours) * 3600 {
            _ = try? BackupManager.writeAutomaticBackup(context: context)
            scheduleBackup()
        }
    }
}

/// Banco do app, para as tarefas em segundo plano.
enum AppStore {
    @MainActor static var container: ModelContainer?
}
