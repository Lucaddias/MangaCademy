import Observation
import SwiftData

@MainActor
@Observable
final class LibraryViewModel {
    let settings = LibrarySettings.shared
    private var downloadCounts: [String: Int] = [:]
    /// Obras cuja lista de capítulos não pôde ser baixada para a última ação.
    var missingListTitles: [String] = []

    /// Abas: "Padrão" (se tiver obras ou não houver categorias) e as categorias criadas.
    func tabs(categories: [MangaCategory], favorites: [Manga]) -> [(id: String, name: String)] {
        let known = Set(categories.map(\.id))
        let hasDefault = categories.isEmpty || favorites.contains { Set($0.categoryIds).isDisjoint(with: known) }
        return (hasDefault ? [("", "Padrão")] : []) + categories.map { ($0.id, $0.name) }
    }

    func activeTab(categories: [MangaCategory], favorites: [Manga]) -> String {
        let ids = tabs(categories: categories, favorites: favorites).map(\.id)
        return ids.contains(settings.selectedCategory) ? settings.selectedCategory : (ids.first ?? "")
    }

    func mangas(in tab: String, categories: [MangaCategory], favorites: [Manga]) -> [Manga] {
        guard settings.showCategoryTabs, !categories.isEmpty else { return favorites }
        let known = Set(categories.map(\.id))
        if tab.isEmpty { return favorites.filter { Set($0.categoryIds).isDisjoint(with: known) } }
        return favorites.filter { $0.categoryIds.contains(tab) }
    }

    func visibleMangas(
        in tab: String,
        favorites: [Manga],
        categories: [MangaCategory],
        activeChapters: [Chapter]
    ) -> [Manga] {
        let started = Set(activeChapters.filter { $0.isRead || $0.lastPageRead > 0 }.map(\.mangaId))
        let bookmarked = Set(activeChapters.filter(\.isBookmarked).map(\.mangaId))
        let candidates = mangas(in: tab, categories: categories, favorites: favorites)
        let byId = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let entries = candidates.map { manga -> LibraryEntry in
            let refs = UnifiedWork.refs(fromJSON: manga.sourcesJSON)
            return LibraryEntry(
                id: manga.id,
                title: manga.title,
                altTitles: refs.map(\.title),
                author: manga.author,
                artist: manga.artist,
                genres: manga.genres,
                sourceNames: refs.map(\.sourceName),
                sourceIds: refs.map(\.sourceId) + [manga.sourceId],
                status: manga.status,
                unreadCount: manga.unreadCount,
                chapterCount: manga.chapterCount,
                lastReadAt: manga.lastReadAt,
                lastUpdated: manga.lastUpdated,
                latestUploadAt: manga.latestUploadAt,
                favoriteAt: manga.favoriteAt,
                isStarted: started.contains(manga.id),
                hasBookmarks: bookmarked.contains(manga.id),
                isDownloaded: (downloadCounts[manga.id] ?? 0) > 0
            )
        }
        var filters = LibraryQuery.Filters()
        filters.unread = settings.filterUnread
        filters.started = settings.filterStarted
        filters.completed = settings.filterCompleted
        filters.bookmarked = settings.filterBookmarked
        filters.downloaded = DownloadSettings.shared.downloadedOnly ? .include : settings.filterDownloaded
        filters.tags = settings.filterTags
        return LibraryQuery.apply(entries, filters: filters, search: "", sort: settings.sort, ascending: settings.ascending, seed: settings.randomSeed)
            .compactMap { byId[$0.id] }
    }

    /// Garante a lista completa antes de usar a salva. Sem rede nem espera quando ela já existe.
    /// Guarda em `missingListTitles` as obras que não puderam ser carregadas.
    private func loadMissingLists(_ mangas: [Manga], context: ModelContext) async {
        let failed = await LibraryUpdater.loadMissingChapterLists(mangas, context: context)
        missingListTitles = mangas.filter { failed.contains($0.id) }.map(\.title)
    }

    /// Como `readingTarget(for:context:)`, baixando antes a lista adiada.
    func loadReadingTarget(for manga: Manga, context: ModelContext) async -> LibraryReadingTarget? {
        if let target = readingTarget(for: manga, context: context) { return target }
        await loadMissingLists([manga], context: context)
        return readingTarget(for: manga, context: context)
    }

    func markRead(_ read: Bool, mangas: [Manga], context: ModelContext) async {
        // Sem lista, tudo já conta como não lido.
        if read { await loadMissingLists(mangas, context: context) }
        for manga in mangas {
            ChapterStore.setAllRead(read, mangaId: manga.id, context: context)
        }
    }

    func remove(_ mangas: [Manga], context: ModelContext) {
        LibraryActions.removeFromLibrary(mangas, context: context)
    }

    func readingTarget(for manga: Manga, context: ModelContext) -> LibraryReadingTarget? {
        let list = ChapterStore.savedChapterList(for: manga, context: context)
        let progress = ChapterProgress(records: ChapterStore.records(mangaId: manga.id, context: context), mangaId: manga.id)
        guard let index = list.lastIndex(where: { !progress.isRead($0) }) else { return nil }
        let work = UnifiedWork(libraryManga: manga)
        return LibraryReadingTarget(mangaId: manga.id, title: manga.title, coverUrl: work.coverUrl, chapters: list, index: index)
    }

    /// Põe na fila os capítulos não lidos das obras selecionadas.
    func downloadUnread(in mangas: [Manga], context: ModelContext) async {
        await loadMissingLists(mangas, context: context)
        for manga in mangas {
            let list = ChapterStore.savedChapterList(for: manga, context: context)
            let progress = ChapterProgress(records: ChapterStore.records(mangaId: manga.id, context: context), mangaId: manga.id)
            DownloadManager.shared.enqueue(list.filter { !progress.isRead($0) }, mangaId: manga.id, mangaTitle: manga.title)
        }
    }

    func downloadCount(for manga: Manga) -> Int? {
        downloadCounts[manga.id]
    }

    func refreshDownloadCounts(favorites: [Manga]) {
        var counts: [String: Int] = [:]
        for manga in favorites {
            let count = DownloadStore.shared.downloadedCount(mangaId: manga.id)
            if count > 0 { counts[manga.id] = count }
        }
        downloadCounts = counts
    }
}
