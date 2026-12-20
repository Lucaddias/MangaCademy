import Foundation
import SwiftData

/// Números de Mais › Estatísticas.
struct LibraryStats: Equatable {
    var library = 0
    var completed = 0
    var started = 0
    var chaptersRead = 0
    var unread = 0
    var readingTime: Double = 0
    var downloaded = 0
    var sources = 0

    /// Só materializa capítulos com progresso: os nunca abertos são a maior parte do banco e não mudam nenhum número.
    @MainActor
    static func load(context: ModelContext, downloads: DownloadStore = .shared) -> LibraryStats {
        var stats = LibraryStats()
        let favorites = (try? context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.isFavorite == true }))) ?? []
        let ids = Set(favorites.map(\.id))
        var opened = FetchDescriptor<Chapter>(predicate: #Predicate { $0.isRead || $0.lastPageRead > 0 })
        opened.propertiesToFetch = [\.mangaId, \.isRead]
        let progress = (try? context.fetch(opened)) ?? []
        stats.library = favorites.count
        stats.completed = favorites.filter { $0.status == 2 }.count
        stats.started = Set(progress.map(\.mangaId)).intersection(ids).count
        stats.chaptersRead = progress.filter(\.isRead).count
        stats.unread = favorites.reduce(0) { $0 + $1.unreadCount }
        stats.sources = Set(favorites.flatMap { manga in UnifiedWork.refs(fromJSON: manga.sourcesJSON).map(\.sourceId) + [manga.sourceId] }).count
        var history = FetchDescriptor<HistoryEntry>()
        history.propertiesToFetch = [\.timeRead]
        stats.readingTime = ((try? context.fetch(history)) ?? []).reduce(0) { $0 + $1.timeRead }
        stats.downloaded = favorites.reduce(0) { $0 + downloads.downloadedCount(mangaId: $1.id) }
        return stats
    }
}
