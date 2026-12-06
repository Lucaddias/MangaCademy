import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class UpdatesViewModel {
    let updater = LibraryUpdater.shared
    var categoryFilter: String?
    private var entries: [UpdateEntry] = []
    private(set) var hasLoadedFeed = false

    func reloadFeed(container: ModelContainer) async {
        do {
            let cutoff = Date().addingTimeInterval(-90 * 86_400)
            let loaded = try await UpdatesFeed.load(container: container, since: cutoff)
            try Task.checkCancellation()
            entries = loaded
            hasLoadedFeed = true
        } catch {
            // Mantém a lista anterior enquanto outra atualização é preparada.
        }
    }

    func items(
        favorites: [Manga],
        categories: [MangaCategory],
        onlyUnread: Bool,
        onlyDownloaded: Bool
    ) -> [UpdateItem] {
        let knownCategoryIDs = Set(categories.map(\.id))
        let categoryIDsByMangaID = Dictionary(
            favorites.map { ($0.id, Set($0.categoryIds).intersection(knownCategoryIDs)) },
            uniquingKeysWith: { first, _ in first }
        )
        return UpdatesFeed.items(entries, favorites: favorites).filter { item in
            if onlyUnread && item.isRead { return false }
            if (onlyDownloaded || DownloadSettings.shared.downloadedOnly) && !item.isDownloaded { return false }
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

    func prepare() async {
        if UpdateSettings.shared.notify {
            _ = await UpdateNotifier.ensurePermission()
        }
        UpdateNotifier.clearBadge()
    }
}
