import Foundation

/// Capítulo novo de uma obra da biblioteca.
struct UpdateItem: Identifiable {
    let chapter: SourceChapterItem
    let manga: Manga
    let date: Date
    let isRead: Bool
    var id: String { "\(manga.id)|\(chapter.id)" }
}

enum UpdatesFeed {
    /// Capítulos que entraram depois de a obra ir para a biblioteca, no idioma dela, sem repetição.
    @MainActor
    static func items(records: [Chapter], favorites: [Manga]) -> [UpdateItem] {
        let byId = Dictionary(favorites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let excludedByMangaId = Dictionary(
            byId.map { ($0.key, Set($0.value.excludedScanlators)) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen = Set<String>()
        var readKeys = Set<String>()
        for record in records where record.isRead { readKeys.insert("\(record.mangaId)|\(ChapterStore.progressKey(record))") }
        var result: [UpdateItem] = []
        for record in records {
            guard let date = record.dateFetch, let manga = byId[record.mangaId],
                  date > (manga.favoriteAt ?? .distantPast).addingTimeInterval(1) else { continue }
            if let language = manga.preferredLanguage,
               LanguageCode.base(record.language ?? "all") != LanguageCode.base(language) { continue }
            let key = "\(manga.id)|\(ChapterStore.progressKey(record))"
            let item = ChapterStore.item(from: record)
            if ScanlatorFilter.isExcluded(item, excluded: excludedByMangaId[manga.id] ?? []) { continue }
            guard seen.insert(key).inserted else { continue }
            result.append(UpdateItem(chapter: item, manga: manga, date: date, isRead: record.isRead || readKeys.contains(key)))
        }
        return result
    }
}
