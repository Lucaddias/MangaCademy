import Foundation
import SwiftData
import Testing
@testable import MihonReader

@MainActor
struct UpdatesTests {
    private func makeContext() throws -> ModelContext {
        let schema = ModelStore.schema
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        return ModelContext(container)
    }

    @Test func restrictionsAndCategories() throws {
        let context = try makeContext()
        let completed = Manga(sourceId: "s", remoteUrl: "/a", title: "A", status: 2, isFavorite: true)
        let ongoing = Manga(sourceId: "s", remoteUrl: "/b", title: "B", status: 1, isFavorite: true)
        ongoing.categoryIds = ["cat"]
        let unread = Manga(sourceId: "s", remoteUrl: "/c", title: "C", status: 1, isFavorite: true)
        unread.unreadCount = 4
        [completed, ongoing, unread].forEach(context.insert)

        let settings = UpdateSettings(defaults: UserDefaults(suiteName: "upd-\(UUID().uuidString)")!)
        settings.skipCompleted = true
        let all = LibraryUpdater.candidates([completed, ongoing, unread], categoryId: nil, knownCategories: ["cat"], settings: settings, startedIds: [])
        #expect(Set(all.map(\.title)) == ["B", "C"])

        settings.skipWithUnread = true
        settings.excludedCategories = ["cat"]
        #expect(LibraryUpdater.candidates([completed, ongoing, unread], categoryId: nil, knownCategories: ["cat"], settings: settings, startedIds: []).isEmpty)

        let tab = LibraryUpdater.candidates([completed, ongoing, unread], categoryId: "cat", knownCategories: ["cat"], settings: settings, startedIds: [])
        #expect(tab.map(\.title) == ["B"])
    }

    /// O predicado com data opcional usado na aba Novidades roda no SwiftData e só traz
    /// capítulos que entraram depois de a obra ir para a biblioteca.
    @Test func feedShowsOnlyNewChapters() throws {
        let context = try makeContext()
        let manga = Manga(sourceId: "s", remoteUrl: "/a", title: "A", isFavorite: true)
        manga.favoriteAt = Date(timeIntervalSinceNow: -10 * 86_400)
        context.insert(manga)
        let old = Chapter(mangaId: manga.id, remoteUrl: "/1", name: "1", chapterNumber: 1, orderIndex: 0, sourceId: "s")
        old.dateFetch = manga.favoriteAt
        let new = Chapter(mangaId: manga.id, remoteUrl: "/2", name: "2", chapterNumber: 2, orderIndex: 1, sourceId: "s")
        new.dateFetch = Date()
        let ancient = Chapter(mangaId: manga.id, remoteUrl: "/0", name: "0", chapterNumber: 0.5, orderIndex: 2, sourceId: "s")
        ancient.dateFetch = Date(timeIntervalSinceNow: -400 * 86_400)
        [old, new, ancient].forEach(context.insert)
        try context.save()

        let cutoff = Date().addingTimeInterval(-90 * 86_400)
        let recent = try context.fetch(FetchDescriptor<Chapter>(predicate: #Predicate { $0.dateFetch.flatMap { $0 > cutoff } == true }))
        #expect(Set(recent.map(\.name)) == ["1", "2"])
        let items = UpdatesFeed.items(records: recent, favorites: [manga])
        #expect(items.map(\.chapter.name) == ["2"])
    }

    @Test func excludedDuplicateDoesNotHideAllowedScanlator() {
        let manga = Manga(sourceId: "s", remoteUrl: "/a", title: "A", isFavorite: true)
        manga.favoriteAt = Date(timeIntervalSinceNow: -10 * 86_400)
        manga.excludedScanlators = ["Blocked"]

        let excluded = Chapter(mangaId: manga.id, remoteUrl: "/blocked", name: "Chapter 1", chapterNumber: 1, orderIndex: 0, scanlator: "Blocked", sourceId: "s")
        excluded.dateFetch = Date()
        let allowed = Chapter(mangaId: manga.id, remoteUrl: "/allowed", name: "Chapter 1", chapterNumber: 1, orderIndex: 1, scanlator: "Allowed", sourceId: "s")
        allowed.dateFetch = Date()

        let items = UpdatesFeed.items(records: [excluded, allowed], favorites: [manga])

        #expect(items.map(\.chapter.remoteUrl) == ["/allowed"])
    }

    /// A atualização da biblioteca consulta só as fontes do idioma preferido da obra.
    /// Consultar todas as fontes e idiomas era o que deixava a atualização lenta.
    @Test func libraryUpdateLimitsRefsToPreferredLanguage() throws {
        let pt = WorkSourceRef(sourceId: "md", sourceName: "MangaDex", remoteUrl: "/pt", title: "A", coverUrl: nil, languages: ["pt-br"])
        let en = WorkSourceRef(sourceId: "ck", sourceName: "Comick", remoteUrl: "/en", title: "A", coverUrl: nil, languages: ["en"])
        let es = WorkSourceRef(sourceId: "es", sourceName: "Fonte ES", remoteUrl: "/es", title: "A", coverUrl: nil, languages: ["es"])
        let work = try #require(UnifiedWork(id: "a", title: "A", coverUrl: nil, refs: [en, es, pt]))

        let preferred = WorkLoader.refsToLoad(work: work, filter: .all, preferredLanguage: "pt-br", maxRefs: 4)
        #expect(preferred.map(\.remoteUrl) == ["/pt"])

        let capped = WorkLoader.refsToLoad(work: work, filter: .all, preferredLanguage: nil, maxRefs: 2)
        #expect(capped.count == 2)

        let all = WorkLoader.refsToLoad(work: work, filter: .all, preferredLanguage: nil, maxRefs: nil)
        #expect(Set(all.map(\.remoteUrl)) == ["/pt", "/en", "/es"])
    }

    /// `ChapterStore.sync` devolve só os capítulos que chegaram agora: é isso que vira aviso.
    /// A primeira lista da obra não conta como novidade.
    @Test func syncReportsOnlyChaptersThatArrivedAfterTheFirstList() throws {
        let context = try makeContext()
        let manga = Manga(sourceId: "s", remoteUrl: "/a", title: "A", isFavorite: true)
        manga.favoriteAt = Date(timeIntervalSinceNow: -30 * 86_400)
        context.insert(manga)

        func item(_ number: Int) -> SourceChapterItem {
            SourceChapterItem(
                remoteUrl: "/\(number)",
                name: "\(number)",
                chapterNumber: Double(number),
                orderIndex: number,
                language: "pt-br",
                sourceId: "s",
                mangaRemoteUrl: "/a"
            )
        }

        let first = ChapterStore.sync(["pt-br": [item(1)]], manga: manga, context: context)
        #expect(first.isEmpty)

        let second = ChapterStore.sync(["pt-br": [item(1), item(2)]], manga: manga, context: context)
        #expect(second.count == 1)
        let inserted = try context.fetch(FetchDescriptor<Chapter>()).filter { second.contains($0.id) }
        #expect(inserted.map(\.name) == ["2"])
        #expect(inserted.allSatisfy { chapter in
            guard let date = chapter.dateFetch, let favorite = manga.favoriteAt else { return false }
            return date > favorite
        })

        let third = ChapterStore.sync(["pt-br": [item(1), item(2)]], manga: manga, context: context)
        #expect(third.isEmpty)
    }
}
