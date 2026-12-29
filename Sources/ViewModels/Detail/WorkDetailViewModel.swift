import Foundation
import Observation
import SwiftData

/// Estado da tela de detalhe: carrega a obra pelo `WorkLoader` e cuida da escolha do idioma,
/// das scans escondidas e da fonte preferida.
@MainActor
@Observable
final class WorkDetailViewModel {
    private(set) var work: UnifiedWork
    private(set) var detail: SourceMangaDetail?
    /// Capítulos de todas as fontes, antes de esconder scans e tirar repetidos.
    private(set) var rawChapters: [SourceChapterItem] = []
    private(set) var chaptersByLanguage: [String: [SourceChapterItem]] = [:]
    private(set) var languages: [String] = []
    private(set) var pendingSources = 0
    private(set) var failures: [String] = []
    private(set) var loadedSourceCount = 0
    private(set) var hasLoaded = false
    /// Alguma fonte marcou a obra como conteúdo adulto.
    private(set) var isAdult = false
    /// Plano por idioma (chave = raiz do idioma): estimativa do grafo, fonte principal e reservas.
    private(set) var languageStatus: [String: LanguageSourceStatus] = [:]
    var selectedLanguage: String?

    /// Scans e fontes escondidas (`ScanlatorFilter`) e fonte preferida nos capítulos repetidos.
    var excluded: Set<String> = [] { didSet { regroup() } }
    var preferredSourceId: String? { didSet { regroup() } }
    var blockedRefs: [WorkSourceRef] = []

    private var userPickedLanguage = false
    private var syncingInitialFavorite = false
    private var filter: LanguageFilter = .all
    private var savedLanguage: String?
    private var localChapters: [SourceChapterItem] = []
    private var remoteChapters: [SourceChapterItem] = []
    /// Cada carga ganha um número; respostas de uma carga substituída são ignoradas.
    private var loadGeneration = 0
    /// Carga atual: idiomas ainda não consultados são pedidos a ela ao tocar na aba.
    private var loader: WorkLoader?
    /// Cargas do mesmo `WorkLoader` rodam uma depois da outra (ele não aceita duas ao mesmo tempo).
    private var loadChain: Task<Void, Never>?

    var didUserPickLanguage: Bool { userPickedLanguage }
    var hasRemoteChapters: Bool { !remoteChapters.isEmpty }
    var canPersistSelectedLanguage: Bool {
        // Aba ainda não carregada guarda só a raiz ("pt"); o código salvo precisa ser o dos capítulos ("pt-BR").
        if let selectedLanguage, isPendingLanguage(selectedLanguage) { return false }
        return userPickedLanguage || (!isLoading && hasLoaded && hasRemoteChapters)
    }

    /// Idioma que pode ser gravado na obra: nunca a raiz de uma aba que ainda não carregou.
    var persistableSelectedLanguage: String? {
        guard let selectedLanguage, !isPendingLanguage(selectedLanguage) else { return nil }
        return selectedLanguage
    }

    init(work: UnifiedWork) {
        self.work = work
        self.isAdult = work.isAdult
    }

    var isLoading: Bool { pendingSources > 0 }

    var chapters: [SourceChapterItem] {
        guard !isAdult, let selectedLanguage else { return [] }
        return chaptersByLanguage[selectedLanguage] ?? []
    }

    var displayTitle: String { work.title }
    var coverUrl: String? { work.coverUrl ?? detail?.coverUrl }
    var coverReferer: String? {
        work.coverSourceId.flatMap { SourceRouter.shared.getSource(id: $0)?.imageReferer }
    }

    /// Scans de todos os capítulos (de todos os idiomas), em ordem alfabética.
    var allScanlators: [String] {
        Array(Set(rawChapters.flatMap(ScanlatorFilter.scanlators(of:)))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Fontes com capítulos carregados primeiro, depois as outras fontes conhecidas da obra
    /// (reservas ainda não consultadas), para escolher a preferida ou esconder uma fonte.
    var chapterSourceIds: [String] {
        var seen: [String] = []
        for chapter in rawChapters where !seen.contains(chapter.sourceId) { seen.append(chapter.sourceId) }
        for ref in work.refs where !seen.contains(ref.sourceId) { seen.append(ref.sourceId) }
        return seen
    }

    /// Fontes distintas conhecidas da obra (o grafo do inventário acrescenta as que faltam).
    var knownSourceCount: Int { Set(work.refs.map(\.sourceId)).count }

    /// Fonte principal do idioma e quantas reservas ainda há, para o cabeçalho dos capítulos.
    func sourceSummary(for language: String) -> (name: String, reserves: Int)? {
        guard let status = languageStatus[LanguageCode.base(language)],
              let current = status.currentRefId,
              let ref = work.refs.first(where: { $0.id == current }) else { return nil }
        return (ref.sourceName, status.reserveRefIds.count)
    }

    func pickLanguage(_ language: String) {
        userPickedLanguage = true
        selectedLanguage = language
        requestLanguageIfNeeded(language)
    }

    /// Idioma que o plano conhece mas ainda não foi à rede (só a estimativa do grafo).
    func isPendingLanguage(_ language: String) -> Bool {
        chaptersByLanguage[language] == nil && languageStatus[Self.base(language)].map { !$0.resolved && !$0.exhausted } == true
    }

    /// Capítulos estimados pelo grafo para um idioma ainda não carregado.
    func estimatedCount(for language: String) -> Int? {
        languageStatus[Self.base(language)]?.estimatedChapters.map { Int($0) }
    }

    private static func base(_ language: String) -> String {
        language == "all" ? "all" : LanguageCode.base(language)
    }

    /// Consulta a principal do idioma (e as reservas, se precisar) quando ela ainda não foi pedida.
    private func requestLanguageIfNeeded(_ language: String) {
        guard let loader, let status = languageStatus[Self.base(language)], !status.active else { return }
        languageStatus[Self.base(language)]?.active = true
        pendingSources += 1
        let previous = loadChain
        let generation = loadGeneration
        loadChain = Task { [weak self] in
            await previous?.value
            guard let self, self.loadGeneration == generation else { return }
            await loader.loadLanguage(language)
        }
    }

    func seedLocalSnapshot(
        records: [Chapter],
        mangaId: String,
        filter: LanguageFilter,
        savedLanguage: String?
    ) {
        self.filter = filter
        if let savedLanguage, !userPickedLanguage {
            self.savedLanguage = savedLanguage
            self.selectedLanguage = savedLanguage
        }
        var snapshot: [SourceChapterItem] = []
        for record in records where record.mangaId == mangaId && record.dateFetch != nil {
            let raw = ChapterStore.item(from: record)
            guard let ref = matchingRef(for: raw) else { continue }
            let sourceLang = SourceRouter.shared.getSource(id: ref.sourceId)?.language
                ?? (ref.languages.count == 1 ? ref.languages[0] : "all")
            if let normalized = WorkLoadState.normalize([raw], ref: ref, sourceLanguage: sourceLang).first {
                snapshot.append(normalized)
            }
        }
        localChapters = snapshot
        regroup()
    }

    func load(filter: LanguageFilter, savedLanguage: String?) async {
        guard !hasLoaded else { return }
        let diagnostics = OperationalDiagnostics.shared
        let operation = diagnostics.begin("work_chapter_list", screen: "work_detail")
        hasLoaded = true
        self.filter = filter
        if let savedLanguage {
            self.savedLanguage = savedLanguage
            if !userPickedLanguage { selectedLanguage = savedLanguage }
        }
        regroup()

        loadGeneration += 1
        let generation = loadGeneration
        let loader = WorkLoader(
            work: work,
            filter: filter,
            priorityLanguages: [userPickedLanguage ? selectedLanguage : savedLanguage].compactMap { $0 },
            preferredSourceId: preferredSourceId,
            excludedRefIds: DetachedSourceRefs.ids(forWork: work.id),
            excludedSourceIds: excludedSourceIds,
            lazyLanguages: true
        )
        self.loader = loader
        loader.onUpdate = { [weak self] state, pendingSources in
            guard let self, self.loadGeneration == generation else { return }
            self.apply(state: state, pendingSources: pendingSources)
        }
        let task = Task { await loader.load() }
        loadChain = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        let result: DiagnosticEvent.Result
        if Task.isCancelled { result = .abandoned }
        else if !chapters.isEmpty { result = .success }
        else { result = failures.isEmpty ? .empty : .failure }
        diagnostics.end(operation, result)
    }

    func reload() async {
        hasLoaded = false
        syncingInitialFavorite = false
        failures = []
        remoteChapters = []
        loadedSourceCount = 0
        languageStatus = [:]
        loader = nil
        regroup()
        await load(filter: filter, savedLanguage: userPickedLanguage ? selectedLanguage : savedLanguage)
    }

    /// Anexa uma fonte achada à mão e recarrega.
    func attach(_ ref: WorkSourceRef) async {
        DetachedSourceRefs.remove(ref.id, forWork: work.id)
        work.merge(ref: ref, altTitles: [])
        await reload()
    }

    /// Separa uma fonte unificada por engano. Fica lembrada para o grafo não juntá-la de novo.
    func detach(refId: String) async {
        guard work.refs.count > 1 else { return }
        DetachedSourceRefs.add(refId, forWork: work.id)
        work.refs.removeAll { $0.id == refId }
        await reload()
    }

    /// Fontes escondidas no filtro de scans: não servem como principal de idioma.
    private var excludedSourceIds: Set<String> {
        let prefix = ScanlatorFilter.sourceKey("")
        return Set(excluded.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    /// Usa a capa desta fonte.
    func useCover(of ref: WorkSourceRef) {
        guard let cover = ref.coverUrl else { return }
        work.coverUrl = cover
        work.coverSourceId = ref.sourceId
    }

    func apply(state: WorkLoadState, pendingSources: Int) {
        self.pendingSources = pendingSources
        self.loadedSourceCount = state.loadedSourceCount
        // A capa escolhida na tela (`useCover`) não volta para a do loader a cada idioma carregado.
        let cover = work.coverUrl, coverSource = work.coverSourceId
        work = state.work
        if let cover {
            work.coverUrl = cover
            work.coverSourceId = coverSource
        }
        failures = state.failures
        blockedRefs = state.blockedRefs
        remoteChapters = state.chapters
        isAdult = isAdult || state.isAdult
        languageStatus = state.languageStatus
        regroup()

        if let merged = state.mergedDetail(filter: filter) {
            detail = merged
        }
    }

    private func matchingRef(for item: SourceChapterItem) -> WorkSourceRef? {
        work.refs.first { ref in
            ref.sourceId == item.sourceId && (item.mangaRemoteUrl.isEmpty || ref.remoteUrl == item.mangaRemoteUrl)
        }
    }

    private func isAttached(_ item: SourceChapterItem) -> Bool {
        matchingRef(for: item) != nil
    }

    private var effectiveRawChapters: [SourceChapterItem] {
        let validLocal = localChapters.filter(isAttached)
        if remoteChapters.isEmpty {
            if loadedSourceCount > 0 && pendingSources == 0 && failures.isEmpty {
                return []
            }
            return validLocal
        }
        if pendingSources > 0 {
            let loadedSources = Set(remoteChapters.map(\.sourceId))
            let pendingLocal = validLocal.filter { !loadedSources.contains($0.sourceId) }
            return remoteChapters + pendingLocal
        }
        return remoteChapters
    }

    private func regroup() {
        rawChapters = effectiveRawChapters
        let visible = rawChapters.filter { !ScanlatorFilter.isExcluded($0, excluded: excluded) }
        chaptersByLanguage = SourceAggregator.shared.chaptersByLanguage(visible, preferredSourceId: preferredSourceId)
        languages = SourceAggregator.shared.sortedLanguages(chaptersByLanguage, filter: filter)
        // Idiomas do plano ainda não consultados: aparecem com a estimativa e carregam ao tocar.
        let loadedBases = Set(languages.map(Self.base))
        let pending = languageStatus.values
            .filter { !$0.resolved && !$0.exhausted && $0.language != "all" && !loadedBases.contains($0.language) }
            .sorted { ($0.estimatedChapters ?? -1, $1.language) > ($1.estimatedChapters ?? -1, $0.language) }
            .map(\.language)
        languages += pending
        var preferred = userPickedLanguage ? selectedLanguage : savedLanguage
        // Aba pendente usa a raiz ("pt"); depois de carregar, o código completo ("pt-BR").
        if let current = preferred, chaptersByLanguage[current] == nil,
           let loaded = chaptersByLanguage.keys
               .filter({ Self.base($0) == Self.base(current) })
               .max(by: { (chaptersByLanguage[$0]?.count ?? 0, $1) < (chaptersByLanguage[$1]?.count ?? 0, $0) }) {
            preferred = loaded
            if userPickedLanguage { selectedLanguage = loaded }
        }
        if let current = preferred, chaptersByLanguage[current] == nil, pending.contains(Self.base(current)) {
            preferred = Self.base(current)
        }
        if let preferred, chaptersByLanguage[preferred] != nil || pending.contains(preferred) {
            selectedLanguage = preferred
        } else if let preferred, pendingSources > 0 {
            selectedLanguage = preferred
        } else {
            selectedLanguage = languages.first
        }
    }

    // MARK: - Downloads

    /// Baixa, cancela, tenta de novo ou apaga, conforme o estado.
    func toggleDownload(_ ch: SourceChapterItem, mangaId: String) {
        let manager = DownloadManager.shared
        switch manager.state(of: ch, mangaId: mangaId) {
        case .none:
            manager.enqueue([ch], mangaId: mangaId, mangaTitle: displayTitle)
        case .failed:
            manager.delete([ch], mangaId: mangaId)
            manager.enqueue([ch], mangaId: mangaId, mangaTitle: displayTitle)
        case .queued, .downloading, .downloaded:
            manager.delete([ch], mangaId: mangaId)
        }
    }

    enum DownloadChoice { case next(Int), unread, all, bookmarked }

    func download(_ choice: DownloadChoice, mangaId: String, progress: ChapterProgress) {
        // A lista vai do mais novo para o mais antigo; "próximos" segue a ordem de leitura.
        let oldestFirst = Array(self.chapters.reversed())
        let chapters: [SourceChapterItem]
        switch choice {
        case .next(let count): chapters = Array(oldestFirst.filter { !progress.isRead($0) }.prefix(count))
        case .unread: chapters = oldestFirst.filter { !progress.isRead($0) }
        case .all: chapters = oldestFirst
        case .bookmarked: chapters = oldestFirst.filter { progress.isBookmarked($0) }
        }
        DownloadManager.shared.enqueue(chapters, mangaId: mangaId, mangaTitle: displayTitle)
    }

    // MARK: - Biblioteca

    /// Já existe na biblioteca com outro id (outra fonte)? Oferece unificar.
    /// Lê a biblioteca só aqui, ao adicionar; abrir o detalhe não carrega os favoritos.
    func duplicate(context: ModelContext) -> Manga? {
        let favorites = (try? context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.isFavorite == true }))) ?? []
        let keys = work.titleKeys.union(TitleKey.keys(for: [displayTitle]))
        return favorites.first { manga in
            !TitleKey.keys(for: [manga.title] + UnifiedWork.refs(fromJSON: manga.sourcesJSON).map(\.title)).isDisjoint(with: keys)
        }
    }

    func addToLibrary(
        existing: Manga?,
        flags: ChapterListFlags,
        categories: [MangaCategory],
        context: ModelContext
    ) -> Manga? {
        let manga: Manga
        let wasFavorite = existing?.isFavorite == true
        if let existing {
            manga = existing
            existing.isFavorite = true
            existing.favoriteAt = Date()
            existing.sourcesJSON = work.refsJSON
        } else {
            // A referência do id da obra: é onde estão o progresso, o histórico e os downloads.
            guard let ref = work.identityRef else { return nil }
            let newManga = Manga(
                sourceId: ref.sourceId,
                remoteUrl: ref.remoteUrl,
                title: displayTitle,
                author: detail?.author,
                artist: detail?.artist,
                desc: detail?.description,
                genres: detail?.genres ?? [],
                status: detail?.status ?? 0,
                coverUrl: coverUrl,
                isFavorite: true
            )
            newManga.sourcesJSON = work.refsJSON
            newManga.preferredLanguage = persistableSelectedLanguage
            newManga.excludedScanlators = Array(excluded)
            newManga.preferredSourceId = preferredSourceId
            newManga.chapterFlags = flags.rawValue
            context.insert(newManga)
            manga = newManga
        }
        let ask = LibraryActions.applyDefaultCategory(to: manga, categories: categories)
        #if NEXUS_INTEGRATION
        if (try? context.save()) != nil, !wasFavorite {
            let titles = UnifiedWork.refs(fromJSON: manga.sourcesJSON).map(\.title) + (detail?.altTitles ?? [])
            NexusConnection.shared.favorite(true, works: [.init(title: manga.title, alternativeTitles: titles)])
        }
        #else
        try? context.save()
        #endif
        if !wasFavorite { syncingInitialFavorite = true }
        saveChapterList(of: manga, context: context)
        if UpdateSettings.shared.notify {
            Task { _ = await UpdateNotifier.ensurePermission() }
        }
        return ask ? manga : nil
    }

    /// Junta as fontes desta obra à que já está na biblioteca.
    func unify(into existing: Manga, context: ModelContext) {
        var refs = UnifiedWork.refs(fromJSON: existing.sourcesJSON)
        for ref in work.refs where !refs.contains(where: { $0.id == ref.id }) { refs.append(ref) }
        existing.sourcesJSON = (try? JSONEncoder().encode(refs)).flatMap { String(data: $0, encoding: .utf8) }
        try? context.save()
    }

    /// Atualiza a obra salva com as fontes/idiomas descobertos.
    func syncLibrary(_ local: Manga?, force: Bool = false, context: ModelContext) {
        guard let local else { return }
        if let detail {
            local.desc = detail.description ?? local.desc
            local.status = detail.status
            if !detail.genres.isEmpty { local.genres = detail.genres }
            if local.author == nil { local.author = detail.author }
            if local.artist == nil { local.artist = detail.artist }
        } else if !force {
            return
        }
        if local.coverUrl == nil { local.coverUrl = coverUrl }
        local.sourcesJSON = work.refsJSON
        try? context.save()
        saveChapterList(of: local, context: context)
    }

    /// Obras da biblioteca guardam a lista de capítulos (base para não lidos e novidades).
    func saveChapterList(of manga: Manga, context: ModelContext) {
        guard manga.isFavorite, syncingInitialFavorite || !isLoading, hasRemoteChapters, !chaptersByLanguage.isEmpty else { return }
        ChapterStore.sync(chaptersByLanguage, manga: manga, context: context, baselineOnly: syncingInitialFavorite)
        if !isLoading { syncingInitialFavorite = false }
    }

    func setExcluded(_ value: Set<String>, manga: Manga?, context: ModelContext) {
        let previousSources = excludedSourceIds
        excluded = value
        manga?.excludedScanlators = value.sorted()
        try? context.save()
        // Esconder ou mostrar uma fonte muda quem é a principal de cada idioma.
        if hasLoaded, excludedSourceIds != previousSources { Task { await reload() } }
    }

    func setPreferredSource(_ value: String?, manga: Manga?, context: ModelContext) {
        preferredSourceId = value
        manga?.preferredSourceId = value
        try? context.save()
        // A preferida vira a principal: se ela ainda não foi consultada, carrega de novo.
        if hasLoaded, let value, !remoteChapters.contains(where: { $0.sourceId == value }) {
            Task { await reload() }
        }
    }

    func setCover(of ref: WorkSourceRef, manga: Manga?, context: ModelContext) {
        useCover(of: ref)
        if let manga {
            manga.coverUrl = ref.coverUrl
            CustomCoverStore.remove(manga.customCoverPath)
            manga.customCoverPath = nil
            try? context.save()
        }
    }
}

/// Referências que o usuário separou de cada obra. O grafo do inventário juntaria essas fontes de
/// novo a cada abertura; guardar só os endereços (sem dados pessoais) basta para respeitar a escolha.
enum DetachedSourceRefs {
    private static let key = "detached_source_refs_v1"

    static func ids(forWork workId: String, defaults: UserDefaults = .standard) -> Set<String> {
        Set(all(defaults)[workId] ?? [])
    }

    static func add(_ refId: String, forWork workId: String, defaults: UserDefaults = .standard) {
        var map = all(defaults)
        var ids = Set(map[workId] ?? [])
        ids.insert(refId)
        map[workId] = ids.sorted()
        defaults.set(map, forKey: key)
    }

    static func remove(_ refId: String, forWork workId: String, defaults: UserDefaults = .standard) {
        var map = all(defaults)
        guard var ids = map[workId], ids.contains(refId) else { return }
        ids.removeAll { $0 == refId }
        map[workId] = ids.isEmpty ? nil : ids
        defaults.set(map, forKey: key)
    }

    private static func all(_ defaults: UserDefaults) -> [String: [String]] {
        defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
    }
}
