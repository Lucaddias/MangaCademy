import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class UpdatesViewModel {
    let updater = LibraryUpdater.shared
    var categoryFilter: String?
    private var downloadVersion = 0

    func downloadsChanged() {
        downloadVersion += 1
    }

    func items(
        records: [Chapter],
        favorites: [Manga],
        categories: [MangaCategory],
        onlyUnread: Bool,
        onlyDownloaded: Bool
    ) -> [UpdateItem] {
        _ = downloadVersion
        let knownCategoryIDs = Set(categories.map(\.id))
        let categoryIDsByMangaID = Dictionary(
            favorites.map { ($0.id, Set($0.categoryIds).intersection(knownCategoryIDs)) },
            uniquingKeysWith: { first, _ in first }
        )
        return UpdatesFeed.items(records: records, favorites: favorites).filter { item in
            if onlyUnread && item.isRead { return false }
            if (onlyDownloaded || DownloadSettings.shared.downloadedOnly) && !DownloadStore.shared.isDownloaded(item.chapter, mangaId: item.manga.id) { return false }
            if let categoryFilter {
                let mine = categoryIDsByMangaID[item.manga.id] ?? []
                return categoryFilter.isEmpty ? mine.isEmpty : mine.contains(categoryFilter)
            }
            return true
        }
    }

    func readingTarget(for item: UpdateItem, context: ModelContext) -> LibraryReadingTarget {
        var list = ChapterStore.savedChapterList(for: item.manga, context: context)
        let key = ChapterStore.progressKey(item.chapter)
        let index: Int
        if let found = list.firstIndex(where: { $0.id == item.chapter.id }) {
            index = found
        } else if let found = list.firstIndex(where: { ChapterStore.progressKey($0) == key }) {
            list[found] = item.chapter
            index = found
        } else {
            list = [item.chapter]
            index = 0
        }
        let work = UnifiedWork(libraryManga: item.manga)
        return LibraryReadingTarget(mangaId: item.manga.id, title: item.manga.title, coverUrl: work.coverUrl, chapters: list, index: index)
    }

    func markAll(_ items: [UpdateItem], read: Bool, context: ModelContext) {
        for item in items where item.isRead != read {
            ChapterStore.setRead(read, chapter: item.chapter, mangaId: item.manga.id, context: context)
        }
    }

    func runUpdate(context: ModelContext) async {
        if UpdateSettings.shared.notify { _ = await UpdateNotifier.ensurePermission() }
        await updater.update(categoryId: nil, context: context)
    }

    /// Primeira carga da aba: mostra na hora o que já está salvo (a lista vem do banco) e, se a
    /// última checagem já passou do intervalo configurado, busca novidades sem bloquear a tela.
    /// É o "pré-carregar" da aba, para ela não abrir vazia esperando a próxima atualização.
    func prepare(context: ModelContext) async {
        if UpdateSettings.shared.notify {
            _ = await UpdateNotifier.ensurePermission()
        }
        UpdateNotifier.clearBadge()
        let hours = UpdateSettings.shared.intervalHours
        guard hours > 0, !updater.isRunning else { return }
        if let last = updater.lastRun, Date().timeIntervalSince(last) < Double(hours) * 3_600 { return }
        await updater.update(categoryId: nil, context: context)
    }
}
