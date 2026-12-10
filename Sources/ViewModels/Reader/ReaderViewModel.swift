import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class ReaderViewModel {
    let settings = ReaderSettings.shared
    let mangaId: String
    let mangaTitle: String
    /// Do mais novo para o mais antigo, como na lista do detalhe.
    let allChapters: [SourceChapterItem]
    let coverUrl: String?

    private(set) var startChapterIndex: Int
    private(set) var segments: [ReaderSegment] = []
    private(set) var isLoading = true
    private(set) var errorMessage: String?
    private(set) var loadingNextIndex: Int?
    private(set) var nextLoadError: String?
    private(set) var modeOverride: ReadingMode?
    private(set) var orientationOverride: ReaderOrientation?
    var position: String?
    var isLandscape = false

    private let modelContext: ModelContext
    private(set) var libraryManga: Manga?
    private let cacheOwner = UUID()
    private var visitedChapters: Set<Int> = []
    private var readerActive = false
    private var sessionReadChapters: Set<Int> = []
    private var lastChapterIndex: Int?
    private var lastTick = Date()
    @ObservationIgnored private let prefetcher = ReaderPrefetcher()
    @ObservationIgnored private var nextChapterTask: Task<Void, Never>?

    init(
        mangaId: String,
        mangaTitle: String,
        chapters: [SourceChapterItem],
        initialChapterIndex: Int,
        coverUrl: String?,
        modelContext: ModelContext
    ) {
        self.mangaId = mangaId
        self.mangaTitle = mangaTitle
        self.allChapters = chapters
        self.startChapterIndex = initialChapterIndex
        self.coverUrl = coverUrl
        self.modelContext = modelContext
    }

    func beginSession() {
        readerActive = true
        loadMangaSettings()
    }

    func resumeReadingTime() {
        lastTick = Date()
    }

    func visitChapter(_ index: Int) {
        visitedChapters.insert(index)
        AutoDownloader.downloadAhead(from: index, in: allChapters, mangaId: mangaId, mangaTitle: mangaTitle, context: modelContext)
    }

    func endSession() {
        readerActive = false
        // Fechar o leitor para a pré-carga e a busca do próximo capítulo (bytes que ninguém vai ver).
        prefetcher.cancelAll()
        nextChapterTask?.cancel()
        nextChapterTask = nil
        loadingNextIndex = nil
        saveProgress()
        updateCacheRetention(closing: true)
        AutoDownloader.deleteRead(
            visitedChapters.filter(allChapters.indices.contains).map { allChapters[$0] },
            mangaId: mangaId,
            context: modelContext
        )
    }

    var mode: ReadingMode { modeOverride ?? settings.defaultMode }
    var orientation: ReaderOrientation { orientationOverride ?? settings.defaultOrientation }
    var incognito: Bool { Preferences.incognito }

    // MARK: - Itens

    var items: [ReaderItem] {
        var result: [ReaderItem] = []
        if let first = segments.first, let previous = previousChapterIndex(before: first.chapterIndex) {
            result.append(.previous(chapterIndex: first.chapterIndex, to: previous))
        }
        let progress = settings.skipRead && !segments.isEmpty ? readProgress() : nil
        for (offset, segment) in segments.enumerated() {
            for page in segment.pages {
                result.append(.page(chapterIndex: segment.chapterIndex, page: page, count: segment.pages.count))
            }
            let next = nextChapterIndex(after: segment.chapterIndex, progress: progress)
            let isLast = offset == segments.count - 1
            // Entre capítulos já carregados a leitura segue direto, salvo aviso de capítulos faltando.
            if isLast || settings.alwaysShowTransition || missingChapters(from: segment.chapterIndex, to: next) > 0 {
                result.append(.transition(from: segment.chapterIndex, to: next))
            }
        }
        return result
    }

    private var useSpreads: Bool {
        mode.isHorizontalPaged && isLandscape && settings.dualPageInLandscape
    }

    var displayItems: [ReaderDisplayItem] {
        let all = items
        guard useSpreads else { return all.map { ReaderDisplayItem(items: [$0]) } }
        var result: [ReaderDisplayItem] = []
        var index = 0
        while index < all.count {
            let item = all[index]
            if case .page(let chapter, let page, _) = item, page.pageNumber > 1, !isWide(page),
               index + 1 < all.count, case .page(let nextChapter, let nextPage, _) = all[index + 1],
               nextChapter == chapter, !isWide(nextPage) {
                result.append(ReaderDisplayItem(items: [item, all[index + 1]]))
                index += 2
            } else {
                result.append(ReaderDisplayItem(items: [item]))
                index += 1
            }
        }
        return result
    }

    private func isWide(_ page: SourcePageItem) -> Bool {
        guard let w = page.width, let h = page.height else { return false }
        return w > h
    }

    var currentDisplay: ReaderDisplayItem? {
        let displays = displayItems
        return displays.first { $0.id == position } ?? displays.first { $0.items.contains { $0.id == position } }
    }

    /// Item que vale para o progresso (numa página dupla, a da direita na ordem de leitura).
    private var currentItem: ReaderItem? { currentDisplay?.items.last }

    var currentChapterIndex: Int { currentItem?.chapterIndex ?? startChapterIndex }

    var currentChapter: SourceChapterItem? {
        allChapters.indices.contains(currentChapterIndex) ? allChapters[currentChapterIndex] : nil
    }

    var currentSegment: ReaderSegment? {
        segments.first { $0.chapterIndex == currentChapterIndex }
    }

    /// Página atual, contando de 1 (na transição, a última do capítulo).
    var currentPage: Int {
        switch currentItem {
        case .page(_, let page, _): return page.pageNumber
        case .transition: return currentSegment?.pages.count ?? 1
        default: return 1
        }
    }

    func displayId(page: Int, chapterIndex: Int) -> String? {
        let target = "\(chapterIndex)-\(page)"
        return displayItems.first { $0.items.contains { $0.id == target } }?.id
    }

    // MARK: - Ordem dos capítulos

    /// Próximo capítulo na ordem de leitura (a lista está do mais novo para o mais antigo),
    /// pulando lidos e repetidos se o usuário pediu.
    func nextChapterIndex(after index: Int) -> Int? {
        nextChapterIndex(after: index, progress: settings.skipRead ? readProgress() : nil)
    }

    private func nextChapterIndex(after index: Int, progress: ChapterProgress?) -> Int? {
        guard allChapters.indices.contains(index) else { return nil }
        let current = allChapters[index]
        var candidate = index - 1
        while candidate >= 0 {
            let chapter = allChapters[candidate]
            let duplicate = settings.skipDuplicates && chapter.chapterNumber >= 0 && chapter.chapterNumber == current.chapterNumber
            let skipRead = progress?.isRead(chapter) == true
            if !duplicate && !skipRead { return candidate }
            candidate -= 1
        }
        return nil
    }

    func previousChapterIndex(before index: Int) -> Int? {
        guard allChapters.indices.contains(index) else { return nil }
        var candidate = index + 1
        while candidate < allChapters.count {
            if !(settings.skipDuplicates && allChapters[candidate].chapterNumber == allChapters[index].chapterNumber) {
                return candidate
            }
            candidate += 1
        }
        return nil
    }

    /// Capítulos que faltam na numeração entre dois capítulos (ex.: do 10 para o 14 faltam 3).
    func missingChapters(from: Int, to: Int?) -> Int {
        guard let to, allChapters.indices.contains(from), allChapters.indices.contains(to) else { return 0 }
        return ChapterGaps.missing(between: allChapters[from].chapterNumber, and: allChapters[to].chapterNumber)
    }

    private func readProgress() -> ChapterProgress {
        ChapterProgress(records: ChapterStore.records(mangaId: mangaId, context: modelContext), mangaId: mangaId)
    }

    // MARK: - Carregamento

    func openChapter(_ index: Int, atLastPage: Bool = false) async {
        let diagnostics = OperationalDiagnostics.shared
        let operation = diagnostics.begin("chapter_page_list", screen: "reader")
        var result: DiagnosticEvent.Result = .abandoned
        defer { diagnostics.end(operation, result) }
        // Ao trocar de capítulo, guarda onde o anterior parou.
        saveProgress()
        prefetcher.cancelAll()
        nextChapterTask?.cancel()
        nextChapterTask = nil
        guard allChapters.indices.contains(index) else {
            result = .unavailable
            errorMessage = "Capítulo indisponível"
            isLoading = false
            return
        }
        startChapterIndex = index
        protectCache(current: index)
        isLoading = true
        errorMessage = nil
        nextLoadError = nil
        loadingNextIndex = nil
        segments = []
        do {
            let segment = try await loadSegment(index)
            guard readerActive, !Task.isCancelled else {
                discardUnprotectedCache(index)
                return
            }
            // Retoma onde parou; capítulo já lido recomeça do início.
            let saved = ChapterStore.record(for: allChapters[index], mangaId: mangaId, context: modelContext)
            let resume = atLastPage ? segment.pages.count
                : saved.map { $0.isRead ? 1 : min(max($0.lastPageRead, 1), segment.pages.count) } ?? 1
            result = .success
            segments = [segment]
            lastChapterIndex = index
            position = displayId(page: resume, chapterIndex: index)
            isLoading = false
            lastTick = Date()
            saveProgress()
            markReadIfFinished()
            prefetchAhead()
        } catch {
            result = .classify(error)
            errorMessage = "Falha ao carregar páginas: \(error.localizedDescription)"
            isLoading = false
        }
    }

    private func loadSegment(_ index: Int) async throws -> ReaderSegment {
        let pages = try await ChapterPageProvider.pages(for: allChapters[index], mangaId: mangaId, dataSaver: settings.isDataSaverActive())
        return ReaderSegment(chapterIndex: index, pages: pages)
    }

    /// Carrega o próximo capítulo no fim da lista, para a leitura continuar sem parar.
    func appendNextChapter(force: Bool = false) {
        guard readerActive, let last = segments.last, loadingNextIndex == nil,
              let next = nextChapterIndex(after: last.chapterIndex) else { return }
        if !force && nextLoadError != nil { return }
        loadingNextIndex = next
        nextLoadError = nil
        nextChapterTask = Task {
            let diagnostics = OperationalDiagnostics.shared
            let operation = diagnostics.begin("next_chapter_page_list", screen: "reader")
            var result: DiagnosticEvent.Result = .abandoned
            defer {
                diagnostics.end(operation, result)
                // Uma carga cancelada não pode limpar o estado da carga que a substituiu.
                if !Task.isCancelled {
                    loadingNextIndex = nil
                    nextChapterTask = nil
                    prefetchAhead()
                }
            }
            do {
                let segment = try await loadSegment(next)
                guard !Task.isCancelled else { return }
                if readerActive && segments.last?.chapterIndex == last.chapterIndex {
                    result = .success
                    segments.append(segment)
                } else {
                    discardUnprotectedCache(next)
                }
            } catch {
                result = .classify(error)
                if readerActive && !Task.isCancelled { nextLoadError = error.localizedDescription }
            }
        }
    }

    func clearCurrentChapterCache() async {
        // Só a pasta deste capítulo: capas e outros capítulos continuam no cache.
        if allChapters.indices.contains(currentChapterIndex) {
            let key = ChapterPageCache.key(for: allChapters[currentChapterIndex])
            await Task.detached { ChapterPageCache.shared.remove(chapter: key) }.value
        }
    }

    func positionChanged() {
        let chapter = currentChapterIndex
        let moved = lastChapterIndex != chapter
        // Passou para o capítulo seguinte na rolagem contínua: o anterior foi terminado.
        if let last = lastChapterIndex, chapter < last {
            markRead(last)
            saveProgress(chapterIndex: last, page: segments.first { $0.chapterIndex == last }?.pages.count)
        }
        lastChapterIndex = chapter
        if moved { protectCache(current: chapter) }
        markReadIfFinished()
        if moved || (currentSegment.map { currentPage >= $0.pages.count } ?? false) { updateCacheRetention() }
        prefetchAhead()
        if let segment = segments.last, segment.chapterIndex == chapter, currentPage >= segment.pages.count - 2 {
            appendNextChapter()
        }
    }

    func reachedEnd(of chapterIndex: Int) {
        markRead(chapterIndex)
        updateCacheRetention()
        appendNextChapter()
    }

    /// Baixa para o disco as próximas páginas antes de chegar nelas.
    private func prefetchAhead() {
        let ahead = ReaderPreloadPolicy.pagesAhead(
            setting: settings.preloadCount,
            onlyOnWifi: settings.preloadOnlyOnWifi,
            onWifi: NetworkMonitor.shared.isOnWifi,
            dataSaver: settings.isDataSaverActive()
        )
        guard readerActive, let current = currentDisplay else {
            prefetcher.update([])
            return
        }
        prefetcher.update(ReaderPreloadPolicy.window(items: items, current: current.items, ahead: ahead))
    }

    // MARK: - Progresso

    /// Grava a página atual no capítulo, no histórico e o tempo de leitura.
    func saveProgress(chapterIndex: Int? = nil, page: Int? = nil) {
        let index = chapterIndex ?? currentChapterIndex
        guard !incognito, !segments.isEmpty, allChapters.indices.contains(index),
              let segment = segments.first(where: { $0.chapterIndex == index }) else { return }
        let ch = allChapters[index]
        let page = min(max(page ?? currentPage, 1), segment.pages.count)
        ChapterStore.saveProgress(page: page, totalPages: segment.pages.count, chapter: ch, mangaId: mangaId, context: modelContext)

        let chapterId = Chapter.storageId(mangaId: mangaId, sourceId: ch.sourceId, remoteUrl: ch.remoteUrl)
        var descriptor = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.id == chapterId })
        descriptor.fetchLimit = 1
        let entry: HistoryEntry
        if let existing = try? modelContext.fetch(descriptor).first {
            entry = existing
        } else {
            entry = HistoryEntry(mangaId: mangaId, chapterId: chapterId, mangaTitle: mangaTitle, chapterName: ch.name, coverUrl: coverUrl)
            modelContext.insert(entry)
        }
        let now = Date()
        // Tempo parado numa página conta até 5 min (depois disso, provavelmente largou o aparelho).
        entry.timeRead += min(max(now.timeIntervalSince(lastTick), 0), 300)
        lastTick = now
        entry.mangaTitle = mangaTitle
        entry.chapterName = ch.name
        entry.coverUrl = coverUrl ?? entry.coverUrl
        entry.readAt = now
        entry.pageNumber = page
        entry.totalPages = segment.pages.count
        entry.sourceId = ch.sourceId
        entry.chapterRemoteUrl = ch.remoteUrl
        entry.mangaRemoteUrl = ch.mangaRemoteUrl
        libraryManga?.lastReadAt = now
        try? modelContext.save()
    }

    /// O capítulo conta como lido ao chegar na última página.
    private func markReadIfFinished() {
        guard let segment = currentSegment, currentPage >= segment.pages.count else { return }
        markRead(segment.chapterIndex)
    }

    private func markRead(_ index: Int) {
        guard allChapters.indices.contains(index) else { return }
        sessionReadChapters.insert(index)
        guard !incognito else { return }
        let ch = allChapters[index]
        guard ChapterStore.record(for: ch, mangaId: mangaId, context: modelContext)?.isRead != true else { return }
        ChapterStore.setRead(true, chapter: ch, mangaId: mangaId, mangaTitle: mangaTitle, context: modelContext)
    }

    private func discardUnprotectedCache(_ index: Int) {
        guard allChapters.indices.contains(index) else { return }
        let key = ChapterPageCache.key(for: allChapters[index])
        Task.detached(priority: .utility) { ChapterPageCache.shared.removeEligible([key]) }
    }

    /// Mantém protegidos apenas o capítulo atual e aquele carregado adiante.
    private func protectCache(current: Int) {
        var indices = [current]
        if let next = nextChapterIndex(after: current) { indices.append(next) }
        let keys = Set(indices.filter(allChapters.indices.contains).map { ChapterPageCache.key(for: allChapters[$0]) })
        ChapterPageCache.shared.setProtected(keys, owner: cacheOwner)
    }

    private func updateCacheRetention(closing: Bool = false) {
        let progress = readProgress()
        let read = allChapters.indices.map { sessionReadChapters.contains($0) || (!incognito && progress.isRead(allChapters[$0])) }
        let partial = allChapters.indices.map { visitedChapters.contains($0) || (!incognito && progress.pageInProgress(allChapters[$0]) != nil) }
        let identities = allChapters.map { ChapterStore.progressKey($0) }
        let indices = ChapterCachePolicy.eligible(read: read, partial: partial, identity: identities)
        var keys = Set(indices.map { ChapterPageCache.key(for: allChapters[$0]) })
        if closing {
            let disposable = segments.map(\.chapterIndex).filter { (incognito || !visitedChapters.contains($0)) && allChapters.indices.contains($0) }
            keys.formUnion(disposable.map { ChapterPageCache.key(for: allChapters[$0]) })
            if incognito {
                keys.formUnion(visitedChapters.filter(allChapters.indices.contains).map { ChapterPageCache.key(for: allChapters[$0]) })
            }
            ChapterPageCache.shared.releaseProtection(owner: cacheOwner)
        }
        let removableKeys = keys
        Task.detached(priority: .utility) { ChapterPageCache.shared.removeEligible(removableKeys) }
    }

    // MARK: - Ajustes da obra

    private func loadMangaSettings() {
        let id = mangaId
        var descriptor = FetchDescriptor<Manga>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        libraryManga = try? modelContext.fetch(descriptor).first
        modeOverride = libraryManga?.readingMode.flatMap(ReadingMode.init(rawValue:))
        orientationOverride = libraryManga?.orientation.flatMap(ReaderOrientation.init(rawValue:))
    }

    func setModeOverride(_ newMode: ReadingMode?) {
        modeOverride = newMode
        libraryManga?.readingMode = newMode?.rawValue
        try? modelContext.save()
    }

    func setOrientationOverride(_ newValue: ReaderOrientation?) {
        orientationOverride = newValue
        libraryManga?.orientation = newValue?.rawValue
        try? modelContext.save()
    }

    func setCover(_ data: Data) -> Bool {
        guard let manga = libraryManga, let name = CustomCoverStore.save(data) else { return false }
        CustomCoverStore.remove(manga.customCoverPath)
        manga.customCoverPath = name
        try? modelContext.save()
        return true
    }
}
