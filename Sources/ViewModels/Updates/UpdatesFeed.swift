import Combine
import Foundation
import SwiftData

/// Capítulo novo de uma obra da biblioteca.
struct UpdateItem: Identifiable {
    let chapter: SourceChapterItem
    let manga: Manga
    let date: Date
    let isRead: Bool
    let isDownloaded: Bool
    var id: String { "\(manga.id)|\(chapter.id)" }
}

/// Valores que podem sair do contexto de leitura sem transportar modelos SwiftData.
struct UpdateEntry: Sendable {
    let chapter: SourceChapterItem
    let mangaId: String
    let date: Date
    let isRead: Bool
    let isDownloaded: Bool
}

enum UpdatesFeed {
    /// SwiftData publica o fim da gravação dos contextos da interface e da atualização.
    static var changes: AnyPublisher<Void, Never> {
        NotificationCenter.default.publisher(for: ModelContext.didSave)
            .filter(affectsFeed)
            .map { _ in () }
            .receive(on: RunLoop.main)
            .eraseToAnyPublisher()
    }

    static func affectsFeed(_ notification: Notification) -> Bool {
        guard let info = notification.userInfo else { return true }
        let invalidation = ModelContext.NotificationKey.invalidatedAllIdentifiers
        if info[invalidation.rawValue] != nil || info[invalidation] != nil { return true }
        let keys: [ModelContext.NotificationKey] = [.insertedIdentifiers, .updatedIdentifiers, .deletedIdentifiers]
        var foundIdentifiers = false
        for key in keys {
            let values = info[key.rawValue] ?? info[key]
            let ids = (values as? Set<PersistentIdentifier>) ?? (values as? [PersistentIdentifier]).map(Set.init)
            guard let ids else { continue }
            foundIdentifiers = foundIdentifiers || !ids.isEmpty
            if ids.contains(where: { $0.entityName == "Chapter" || $0.entityName == "Manga" }) { return true }
        }
        return !foundIdentifiers
    }

    static func load(container: ModelContainer, since cutoff: Date, onlyUnread: Bool = false) async throws -> [UpdateEntry] {
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let favorites = try context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.isFavorite }))
            let predicate: Predicate<Chapter>
            if onlyUnread {
                predicate = #Predicate { $0.dateFetch.flatMap { $0 > cutoff } == true && !$0.isRead }
            } else {
                predicate = #Predicate { $0.dateFetch.flatMap { $0 > cutoff } == true }
            }
            let records = try context.fetch(FetchDescriptor<Chapter>(predicate: predicate, sortBy: [SortDescriptor(\.dateFetch, order: .reverse)]))
            try Task.checkCancellation()
            return entries(records: records, favorites: favorites, checkDownloads: !onlyUnread)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// Liga os resultados aos modelos do contexto da interface.
    @MainActor
    static func items(_ entries: [UpdateEntry], favorites: [Manga]) -> [UpdateItem] {
        let byId = Dictionary(favorites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return entries.compactMap { entry in
            guard let manga = byId[entry.mangaId] else { return nil }
            return UpdateItem(chapter: entry.chapter, manga: manga, date: entry.date, isRead: entry.isRead, isDownloaded: entry.isDownloaded)
        }
    }

    @MainActor
    static func items(records: [Chapter], favorites: [Manga]) -> [UpdateItem] {
        items(entries(records: records, favorites: favorites), favorites: favorites)
    }

    /// Executado no contexto dos modelos consultados pela tarefa.
    private static func entries(records: [Chapter], favorites: [Manga], checkDownloads: Bool = false) -> [UpdateEntry] {
        let byId = Dictionary(favorites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let excludedByMangaId = Dictionary(
            byId.map { ($0.key, Set($0.value.excludedScanlators)) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen = Set<String>()
        var readKeys = Set<String>()
        for record in records where record.isRead { readKeys.insert("\(record.mangaId)|\(ChapterStore.progressKey(record))") }
        var result: [UpdateEntry] = []
        for record in records {
            guard let fetched = record.dateFetch, let manga = byId[record.mangaId] else { continue }
            let favoriteAt = manga.favoriteAt ?? .distantPast
            let date: Date
            if fetched > favoriteAt.addingTimeInterval(1) {
                date = fetched
            } else if manga.favoriteAt != nil,
                      let upload = record.uploadDate,
                      upload > favoriteAt.addingTimeInterval(60),
                      upload <= Date().addingTimeInterval(3_600) {
                date = upload
            } else {
                continue
            }
            if let language = manga.preferredLanguage,
               let recordLanguage = record.language,
               recordLanguage != "all",
               LanguageCode.base(recordLanguage) != LanguageCode.base(language) { continue }
            let key = "\(manga.id)|\(ChapterStore.progressKey(record))"
            let item = ChapterStore.item(from: record)
            if ScanlatorFilter.isExcluded(item, excluded: excludedByMangaId[manga.id] ?? []) { continue }
            guard seen.insert(key).inserted else { continue }
            result.append(UpdateEntry(
                chapter: item,
                mangaId: manga.id,
                date: date,
                isRead: record.isRead || readKeys.contains(key),
                isDownloaded: checkDownloads && DownloadStore.shared.isDownloaded(item, mangaId: manga.id)
            ))
        }
        return result
    }
}
