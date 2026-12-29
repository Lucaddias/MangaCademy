import Foundation
import SwiftData
import Testing
@testable import MihonReader

@MainActor
struct LibraryStatsTests {
    private func makeContext() throws -> ModelContext {
        let config = ModelConfiguration(schema: ModelStore.schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: ModelStore.schema, configurations: config))
    }

    private func downloads() -> DownloadStore {
        DownloadStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("stats-\(UUID().uuidString)"))
    }

    private func insertManga(_ name: String, favorite: Bool, status: Int = 1, unread: Int = 0, in context: ModelContext) -> Manga {
        let manga = Manga(sourceId: "fonte-\(name)", remoteUrl: "/\(name)", title: name, status: status, isFavorite: favorite)
        manga.unreadCount = unread
        context.insert(manga)
        return manga
    }

    @discardableResult
    private func insertChapter(_ number: Int, of manga: Manga, read: Bool = false, page: Int = 0, in context: ModelContext) -> Chapter {
        let chapter = Chapter(mangaId: manga.id, remoteUrl: "/\(number)", name: "Cap. \(number)", chapterNumber: Double(number), orderIndex: number)
        chapter.isRead = read
        chapter.lastPageRead = page
        context.insert(chapter)
        return chapter
    }

    @Test func countsMatchTheWholeDatabase() throws {
        let context = try makeContext()
        let a = insertManga("a", favorite: true, status: 2, unread: 3, in: context)
        let b = insertManga("b", favorite: true, unread: 4, in: context)
        let c = insertManga("c", favorite: true, in: context)
        let outside = insertManga("fora", favorite: false, status: 2, unread: 50, in: context)
        insertChapter(1, of: a, read: true, in: context)
        insertChapter(2, of: a, read: true, page: 5, in: context)
        insertChapter(3, of: a, in: context)
        insertChapter(1, of: b, page: 2, in: context)
        insertChapter(1, of: c, in: context).isBookmarked = true
        insertChapter(1, of: outside, read: true, in: context)
        for (index, seconds) in [30.0, 12.5].enumerated() {
            let entry = HistoryEntry(mangaId: a.id, chapterId: "h\(index)", mangaTitle: "a", chapterName: "x", coverUrl: nil)
            entry.timeRead = seconds
            context.insert(entry)
        }
        try context.save()

        let stats = LibraryStats.load(context: context, downloads: downloads())
        #expect(stats == LibraryStats(
            library: 3, completed: 1,
            started: 2, // só marcador (c) não conta; obra fora da biblioteca também não
            chaptersRead: 3, // capítulos lidos fora da biblioteca contam
            unread: 7, readingTime: 42.5, downloaded: 0, sources: 3
        ))
    }

    @Test func includesChangesNotYetSaved() throws {
        let context = try makeContext()
        let manga = insertManga("a", favorite: true, in: context)
        let chapter = insertChapter(1, of: manga, in: context)
        try context.save()
        #expect(LibraryStats.load(context: context, downloads: downloads()).chaptersRead == 0)
        chapter.isRead = true
        let stats = LibraryStats.load(context: context, downloads: downloads())
        #expect(stats.chaptersRead == 1)
        #expect(stats.started == 1)
    }

    @Test func duplicateLooksOnlyAtTheLibrary() throws {
        let context = try makeContext()
        func detail(_ title: String) -> WorkDetailViewModel {
            let ref = WorkSourceRef(sourceId: "outra", sourceName: "Outra", remoteUrl: "/x", title: title, coverUrl: nil, languages: [])
            return WorkDetailViewModel(work: UnifiedWork(ref: ref))
        }
        let saved = insertManga("Solo Leveling", favorite: true, in: context)
        _ = insertManga("Berserk", favorite: false, in: context)
        try context.save()
        #expect(detail("Solo Leveling").duplicate(context: context)?.id == saved.id)
        #expect(detail("Berserk").duplicate(context: context) == nil)
        #expect(detail("One Piece").duplicate(context: context) == nil)
    }
}
