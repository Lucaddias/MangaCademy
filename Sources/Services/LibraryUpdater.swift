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
    var id: String { mangaId }
}

/// Atualiza a biblioteca: consulta as fontes de cada obra e salva os capítulos novos
/// (equivalente ao `LibraryUpdateJob` do Mihon).
///
/// A rede e o parsing rodam fora da MainActor; só a gravação no SwiftData acontece nela, em
/// pequenos lotes, para a interface continuar respondendo enquanto a barra de progresso anda.
@MainActor
@Observable
final class LibraryUpdater {
    static let shared = LibraryUpdater()

    private(set) var isRunning = false
    private(set) var progress = 0
    private(set) var total = 0
    private(set) var errors: [UpdateError]
    private(set) var lastRun: Date?
    /// Capítulos novos encontrados na última atualização.
    private(set) var lastNewCount = 0

    private static let maxConcurrentWorks = 3
    /// Quantas obras acumular antes de gravar o contexto. Gravar a cada capítulo acorda todas
    /// as `@Query` da interface e é o que fazia o app parecer travado.
    private static let saveEvery = 4
    /// Teto de fontes consultadas por obra. A aba Novidades só mostra o idioma preferido da obra;
    /// consultar todas as fontes/idiomas multiplicava as requisições sem mudar o resultado.
    nonisolated private static let maxRefsPerWork = 4
    private let defaults = UserDefaults.standard
    private var cancelRequested = false

    private init() {
        errors = (defaults.data(forKey: "library_update_errors")).flatMap { try? JSONDecoder().decode([UpdateError].self, from: $0) } ?? []
        lastRun = defaults.object(forKey: "library_update_last_run") as? Date
    }

    /// Obras que entram numa atualização, já com as restrições aplicadas.
    static func candidates(
        _ mangas: [Manga],
        categoryId: String?,
        knownCategories: Set<String>,
        settings: UpdateSettings,
        startedIds: Set<String>,
        now: Date = Date()
    ) -> [Manga] {
        mangas.filter { manga in
            let categories = Set(manga.categoryIds).intersection(knownCategories)
            let effective: Set<String> = categories.isEmpty ? [""] : categories
            if let categoryId {
                guard effective.contains(categoryId) else { return false }
            } else {
                if !settings.includedCategories.isEmpty && effective.isDisjoint(with: settings.includedCategories) { return false }
                if !effective.isDisjoint(with: settings.excludedCategories) { return false }
            }
            if settings.skipCompleted && manga.status == 2 { return false }
            if settings.skipNotStarted && !startedIds.contains(manga.id) { return false }
            if settings.skipWithUnread && manga.unreadCount > 0 { return false }
            // Previsão: só pula se o próximo capítulo é esperado daqui a mais de um dia.
            if settings.skipOutsidePrediction, let next = manga.nextUpdateAt, next > now.addingTimeInterval(86_400) { return false }
            return true
        }
    }

    /// Interrompe a atualização em andamento (o botão "Parar" da barra de progresso).
    func cancel() {
        cancelRequested = true
    }

    /// Atualiza a biblioteca (ou uma categoria, ou obras específicas). Devolve quantos capítulos novos achou.
    @discardableResult
    func update(categoryId: String?, context: ModelContext, mangaIds: Set<String>? = nil, automatic: Bool = false) async -> Int {
        guard !isRunning else { return 0 }
        let settings = UpdateSettings.shared
        if automatic && settings.onlyOnWifi && !NetworkMonitor.shared.isOnWifi { return 0 }

        let favorites = (try? context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.isFavorite == true }))) ?? []
        let categories = Set(((try? context.fetch(FetchDescriptor<MangaCategory>())) ?? []).map(\.id))
        let started = Set(((try? context.fetch(FetchDescriptor<Chapter>(predicate: #Predicate { $0.isRead || $0.lastPageRead > 0 }))) ?? []).map(\.mangaId))
        var list: [Manga]
        if let mangaIds {
            list = favorites.filter { mangaIds.contains($0.id) }
        } else {
            list = Self.candidates(favorites, categoryId: categoryId, knownCategories: categories, settings: settings, startedIds: started)
        }
        // Como no Mihon: fontes com mais obras primeiro, para espalhar as consultas.
        var perSource: [String: Int] = [:]
        for manga in list { perSource[manga.sourceId, default: 0] += 1 }
        list.sort { (perSource[$0.sourceId] ?? 0, $1.title) > (perSource[$1.sourceId] ?? 0, $0.title) }

        isRunning = true
        cancelRequested = false
        progress = 0
        total = list.count
        if mangaIds == nil { errors = [] } else { errors.removeAll { mangaIds?.contains($0.mangaId) == true } }
        let now = Date()
        let snapshots = list.map(UpdateSnapshot.init(manga:))
        let mangaById = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var newByTitle: [(String, Int)] = []
        var newChapters: [String: [SourceChapterItem]] = [:]
        var processed = 0

        var iterator = snapshots.makeIterator()
        await withTaskGroup(of: FetchedWork?.self) { group in
            for _ in 0..<Self.maxConcurrentWorks {
                guard let snapshot = iterator.next() else { break }
                group.addTask { await Self.fetch(snapshot) }
            }
            while let fetched = await group.next() {
                if cancelRequested || Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let fetched, let applied = apply(
                    fetched,
                    mangaById: mangaById,
                    context: context,
                    now: now,
                    refreshMetadata: settings.refreshMetadata
                ) {
                    // Só entra no aviso a obra que realmente ganhou capítulo novo.
                    if applied.count > 0 {
                        newByTitle.append((fetched.snapshot.title, applied.count))
                        newChapters[fetched.snapshot.id] = applied.chapters
                    }
                }
                processed += 1
                progress = processed
                if processed % Self.saveEvery == 0 {
                    try? context.save()
                    // Deixa a interface respirar entre um lote e outro.
                    await Task.yield()
                }
                if let snapshot = iterator.next() {
                    group.addTask { await Self.fetch(snapshot) }
                }
            }
        }

        try? context.save()
        isRunning = false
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

        if newCount > 0, settings.notify {
            await UpdateNotifier.notify(newChapters: newCount, titles: newByTitle.map(\.0))
        }
        return newCount
    }

    private struct AppliedWork {
        let chapters: [SourceChapterItem]
        var count: Int { chapters.count }
    }

    /// Grava uma obra já carregada. Chamado na MainActor, uma obra por vez.
    private func apply(
        _ fetched: FetchedWork,
        mangaById: [String: Manga],
        context: ModelContext,
        now: Date,
        refreshMetadata: Bool
    ) -> AppliedWork? {
        guard let manga = mangaById[fetched.snapshot.id] else { return nil }
        let state = fetched.state
        guard !state.chapters.isEmpty else {
            errors.append(UpdateError(
                mangaId: manga.id,
                title: manga.title,
                message: state.failures.first ?? "Nenhum capítulo encontrado"
            ))
            return nil
        }
        let excluded = fetched.snapshot.excludedScanlators
        let visible = state.chapters.filter { !ScanlatorFilter.isExcluded($0, excluded: excluded) }
        let byLanguage = SourceAggregator.shared.chaptersByLanguage(
            visible,
            preferredSourceId: fetched.snapshot.preferredSourceId
        )
        let newIds = ChapterStore.sync(
            byLanguage,
            manga: manga,
            context: context,
            now: now,
            save: false
        )

        if refreshMetadata, let detail = state.mergedDetail(filter: Preferences.languageFilter) {
            if let desc = detail.description, !desc.isEmpty { manga.desc = desc }
            if detail.status != 0 { manga.status = detail.status }
            if !detail.genres.isEmpty { manga.genres = detail.genres }
            if let cover = state.work.coverUrl ?? detail.coverUrl, manga.customCoverPath == nil { manga.coverUrl = cover }
        }

        let language = Self.language(for: manga, in: byLanguage)
        let chapters = (byLanguage[language] ?? []).filter {
            newIds.contains(Chapter.storageId(mangaId: manga.id, sourceId: $0.sourceId, remoteUrl: $0.remoteUrl))
        }
        return AppliedWork(chapters: chapters)
    }

    /// Idioma que a aba Novidades usa para esta obra: o preferido, depois o do filtro de idioma,
    /// depois o que tem mais capítulos. Compara pela raiz do código ("pt-br" = "pt-BR").
    private static func language(for manga: Manga, in byLanguage: [String: [SourceChapterItem]]) -> String {
        func match(_ code: String) -> String? {
            byLanguage.keys.first { LanguageCode.base($0) == LanguageCode.base(code) }
        }
        if let preferred = manga.preferredLanguage, let key = match(preferred) { return key }
        for candidate in Preferences.languageFilter.preferredLanguages {
            if let key = match(candidate) { return key }
        }
        return byLanguage.max { $0.value.count < $1.value.count }?.key ?? "all"
    }

    // MARK: - Rede fora da MainActor

    private struct UpdateSnapshot: Sendable {
        let id: String
        let title: String
        let work: UnifiedWork
        let preferredLanguage: String?
        let preferredSourceId: String?
        let excludedScanlators: Set<String>

        @MainActor
        init(manga: Manga) {
            id = manga.id
            title = manga.title
            work = UnifiedWork(libraryManga: manga)
            preferredLanguage = manga.preferredLanguage
            preferredSourceId = manga.preferredSourceId
            excludedScanlators = Set(manga.excludedScanlators)
        }
    }

    private struct FetchedWork: Sendable {
        let snapshot: UpdateSnapshot
        let state: WorkLoadState
    }

    private nonisolated static func fetch(_ snapshot: UpdateSnapshot) async -> FetchedWork? {
        guard !Task.isCancelled else { return nil }
        let loader = WorkLoader(
            work: snapshot.work,
            filter: Preferences.languageFilter,
            lookupOtherLanguages: false,
            preferredLanguage: snapshot.preferredLanguage,
            maxRefs: maxRefsPerWork
        )
        await loader.load()
        return FetchedWork(snapshot: snapshot, state: loader.state)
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
            await LibraryUpdater.shared.update(categoryId: nil, context: ModelContext(container), automatic: true)
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }

    /// Se o iOS não rodou a atualização no prazo, roda ao abrir o app.
    @MainActor
    static func catchUpIfNeeded(context: ModelContext) {
        let hours = UpdateSettings.shared.intervalHours
        guard hours > 0 else { return }
        let last = LibraryUpdater.shared.lastRun ?? .distantPast
        if Date().timeIntervalSince(last) > Double(hours) * 3600 {
            Task { await LibraryUpdater.shared.update(categoryId: nil, context: context, automatic: true) }
        }
        let backupHours = BackupSettings.shared.intervalHours
        if backupHours > 0, Date().timeIntervalSince(BackupSettings.shared.lastAutomatic ?? .distantPast) > Double(backupHours) * 3600 {
            try? BackupManager.writeAutomaticBackup(context: context)
            scheduleBackup()
        }
    }
}

/// Banco do app, para as tarefas em segundo plano.
enum AppStore {
    @MainActor static var container: ModelContainer?
}
