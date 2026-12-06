import Foundation
import SwiftData
import SwiftUI
import UIKit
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

    @Test func recentPlansOnlyExactFavoritesWithUnconfirmedSignals() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let old = now.addingTimeInterval(-3_600)
        func item(_ source: String, _ slug: String, _ name: String?, _ date: Date?) -> SourceMangaItem {
            SourceMangaItem(sourceId: source, remoteUrl: slug, title: "Mesmo título", coverUrl: nil,
                            latestChapterName: name, latestChapterDate: date)
        }
        let unchanged = item("nx", "unchanged", "Cap. 4", now)
        let confirmed = try #require(LibraryRecentUpdates.Signal(unchanged))
        let previous = try #require(LibraryRecentUpdates.Signal(item("nx", "changed", "Cap. 3", old)))
        let plan = LibraryRecentUpdates.plan(
            references: [
                "local-A": ["nx:changed", "other:alias"],
                "local-B": ["nx:unchanged"],
                "local-C": ["nx:no-metadata"],
                "local-D": ["nx:old-page"],
            ],
            items: [
                item("nx", "changed", "Cap. 4", now),
                item("other", "alias", "Cap. 4", now),
                item("unrelated", "changed", "Cap. 8", now),
                unchanged,
                item("nx", "unchanged", "Cap. 3", old),
                item("nx", "no-metadata", nil, nil),
                item("nx", "old-page", "Cap. 3", old),
            ],
            confirmed: ["local-A": ["nx:changed": previous], "local-B": ["nx:unchanged": confirmed],
                        "local-D": ["nx:old-page": confirmed]],
            reconciliationDates: [:], initialDate: now, reconcile: false, now: now
        )

        #expect(Set(plan.signalsByWork.keys) == ["local-A"])
        let matches = try #require(plan.signalsByWork["local-A"])
        #expect(Set(matches.keys) == ["nx:changed", "other:alias"])
        #expect(plan.reconcile.isEmpty)
    }

    @Test func recentReconciliationIsBoundedAndStartsAfterGracePeriod() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let old = now.addingTimeInterval(-8 * 86_400)
        let refs = Dictionary(uniqueKeysWithValues: (1...8).map { ("work-\($0)", Set(["source:\($0)"])) })
        let first = LibraryRecentUpdates.plan(references: refs, items: [], confirmed: [:],
                                             reconciliationDates: [:], initialDate: now, reconcile: true, now: now)
        #expect(first.reconcile.isEmpty)

        let later = LibraryRecentUpdates.plan(references: refs, items: [], confirmed: [:],
                                             reconciliationDates: ["work-1": now], initialDate: old, reconcile: true, now: now)
        #expect(later.reconcile == ["work-2", "work-3", "work-4", "work-5"])
    }

    @Test func recentSignalWaitsForAnActualChapter() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let item = SourceMangaItem(sourceId: "nx", remoteUrl: "a", title: "A", coverUrl: nil,
                                   latestChapterName: "Cap. 47.5", latestChapterDate: now)
        let signal = try #require(LibraryRecentUpdates.Signal(item))
        let old = SourceChapterItem(remoteUrl: "old", name: "Capítulo 47", chapterNumber: 47,
                                    orderIndex: 0, uploadDate: now.addingTimeInterval(-3_600), sourceId: "nx", mangaRemoteUrl: "a")
        let new = SourceChapterItem(remoteUrl: "new", name: "Capítulo 47.5", chapterNumber: 47.5,
                                    orderIndex: 1, sourceId: "nx", mangaRemoteUrl: "a")
        #expect(!signal.matches([old]))
        #expect(signal.matches([old, new]))
    }

    @Test func feedRefreshIgnoresChangesInUnrelatedModels() throws {
        let context = try makeContext()
        let manga = Manga(sourceId: "s", remoteUrl: "/a", title: "A")
        let category = MangaCategory(name: "Categoria", order: 0)
        context.insert(manga)
        context.insert(category)
        try context.save()

        let key = ModelContext.NotificationKey.updatedIdentifiers.rawValue
        let unrelated = Notification(name: ModelContext.didSave, userInfo: [key: Set([category.persistentModelID])])
        let relevant = Notification(name: ModelContext.didSave, userInfo: [key: Set([manga.persistentModelID])])
        #expect(!UpdatesFeed.affectsFeed(unrelated))
        #expect(UpdatesFeed.affectsFeed(relevant))
        #expect(UpdatesFeed.affectsFeed(Notification(name: ModelContext.didSave)))
    }

    @Test func backgroundRefreshPublishesNewChaptersAndPreservesProgress() async throws {
        let context = try makeContext()
        let manga = Manga(sourceId: "s", remoteUrl: "/a", title: "A", isFavorite: true)
        let now = Date()
        manga.favoriteAt = now.addingTimeInterval(-60)
        manga.preferredLanguage = "pt-BR"
        context.insert(manga)

        func chapter(_ number: Int, language: String = "pt-BR") -> SourceChapterItem {
            SourceChapterItem(remoteUrl: "/\(number)", name: "Chapter \(number)", chapterNumber: Double(number),
                              orderIndex: number, language: language, sourceId: "s", mangaRemoteUrl: "/a")
        }
        ChapterStore.sync(["pt-BR": [chapter(1)]], manga: manga, context: context)
        ChapterStore.setRead(true, chapter: chapter(1), mangaId: manga.id, context: context)
        ChapterStore.setBookmarked(true, chapter: chapter(1), mangaId: manga.id, context: context)

        let work = UnifiedWork(libraryManga: manga)
        let ref = try #require(work.refs.first)
        var state = WorkLoadState(work: work)
        state.add(ref: ref, sourceLanguage: "pt-BR", detail: SourceMangaDetail(remoteUrl: "/a", title: "A"),
                  chapters: [chapter(1), chapter(2), chapter(5, language: "en")])

        let another = Manga(sourceId: "s", remoteUrl: "/b", title: "B", isFavorite: true)
        another.favoriteAt = manga.favoriteAt
        context.insert(another)
        ChapterStore.sync(["pt-BR": [chapter(3)]], manga: another, context: context)

        let anotherWork = UnifiedWork(libraryManga: another)
        let anotherRef = try #require(anotherWork.refs.first)
        var anotherState = WorkLoadState(work: anotherWork)
        anotherState.add(ref: anotherRef, sourceLanguage: "pt-BR", detail: SourceMangaDetail(remoteUrl: "/b", title: "B"),
                         chapters: [chapter(3), chapter(4)])

        let probe = QueryProbe()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ChapterQueryProbe(probe: probe).modelContainer(context.container))
        window.isHidden = false
        defer { window.isHidden = true }
        try await probe.wait(for: [1, 3])

        let initialFeed = try await UpdatesFeed.load(container: context.container, since: now.addingTimeInterval(-120))
        #expect(initialFeed.isEmpty)

        let works = [(mangaId: manga.id, state: state), (mangaId: another.id, state: anotherState)]
        var failed = WorkLoadState(work: work)
        failed.addFailure("Fonte indisponível")
        let container = context.container
        let results = await confirmation("Uma gravação atualiza o feed") { saved in
            let observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) { notification in
                guard let writer = notification.object as? ModelContext, writer.container === container,
                      UpdatesFeed.affectsFeed(notification) else { return }
                saved()
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            return await LibraryUpdater.persist(
                works + [(mangaId: "unavailable", state: failed)],
                container: container, now: now, refreshMetadata: false, filter: .portuguese
            )
        }
        #expect(try results[0].get().map(\.chapterNumber) == [2])
        #expect(try results[1].get().map(\.chapterNumber) == [4])
        #expect(throws: LibraryUpdater.UpdateFailure.self) { try results[2].get() }
        try await probe.wait(for: [1, 2, 3, 4, 5])
        let records = try context.fetch(FetchDescriptor<Chapter>(sortBy: [SortDescriptor(\.chapterNumber)]))
        #expect(records.map(\.chapterNumber) == [1, 2, 3, 4, 5])
        #expect(records.first?.isRead == true)
        #expect(records.first?.isBookmarked == true)
        #expect(UpdatesFeed.items(records: records, favorites: [manga]).map(\.chapter.chapterNumber) == [2])

        let feed = try await UpdatesFeed.load(container: context.container, since: now.addingTimeInterval(-120))
        #expect(Set(feed.map(\.chapter.chapterNumber)) == [2, 4])
        ChapterStore.setRead(true, chapter: chapter(2), mangaId: manga.id, context: context)
        let unread = try await UpdatesFeed.load(container: context.container, since: now.addingTimeInterval(-120), onlyUnread: true)
        #expect(unread.map(\.chapter.chapterNumber) == [4])

        let repeated = await LibraryUpdater.persist(works, container: context.container, now: now,
                                                   refreshMetadata: false, filter: .portuguese)
        #expect(try repeated.allSatisfy { try $0.get().isEmpty })
    }

    @Test func recentSignalsKeepFifthSourceAndWorksWithUnreadOrCompletedStatus() throws {
        let refs = [
            WorkSourceRef(sourceId: "astral", sourceName: "Astral", remoteUrl: "/a", title: "Rei", coverUrl: nil, languages: ["pt-BR"]),
            WorkSourceRef(sourceId: "bato", sourceName: "Bato", remoteUrl: "/b", title: "Rei", coverUrl: nil, languages: ["pt-BR"]),
            WorkSourceRef(sourceId: "comick", sourceName: "ComicK", remoteUrl: "/c", title: "Rei", coverUrl: nil, languages: ["pt-BR"]),
            WorkSourceRef(sourceId: "lura", sourceName: "Lura", remoteUrl: "/l", title: "Rei", coverUrl: nil, languages: ["pt-BR"]),
            WorkSourceRef(sourceId: "nexustoons", sourceName: "NexusToons", remoteUrl: "rei-dos-saqueadores-de-tumba-fim-da-linha", title: "Rei dos Saqueadores de Tumba: Fim da Linha", coverUrl: nil, languages: ["pt-BR"]),
        ]
        let manga = Manga(sourceId: "nexustoons", remoteUrl: "rei-dos-saqueadores-de-tumba-fim-da-linha", title: "Rei dos Saqueadores de Tumba: Fim da Linha", status: 2, isFavorite: true)
        manga.unreadCount = 5
        manga.preferredLanguage = "pt-BR"
        manga.sourcesJSON = String(data: try JSONEncoder().encode(refs), encoding: .utf8)

        let settings = UpdateSettings(defaults: UserDefaults(suiteName: "upd-recent-\(UUID().uuidString)")!)
        settings.skipCompleted = true
        settings.skipWithUnread = true
        settings.skipNotStarted = true
        settings.skipOutsidePrediction = true

        #expect(LibraryUpdater.candidates([manga], categoryId: nil, knownCategories: [], settings: settings, startedIds: []).isEmpty)

        let signalCandidates = LibraryUpdater.categoryCandidates([manga], categoryId: nil, knownCategories: [], settings: settings)
        #expect(signalCandidates.map(\.id) == [manga.id])

        let (references, eligibleSources) = LibraryUpdater.signalReferences(for: signalCandidates, filter: .portuguese)
        #expect(references[manga.id]?.contains("nexustoons:rei-dos-saqueadores-de-tumba-fim-da-linha") == true)
        #expect(eligibleSources.contains("nexustoons"))

        let now = Date()
        let item = SourceMangaItem(
            sourceId: "nexustoons",
            remoteUrl: "rei-dos-saqueadores-de-tumba-fim-da-linha",
            title: manga.title,
            coverUrl: nil,
            latestChapterName: "Cap. 37",
            latestChapterDate: now
        )
        let plan = LibraryRecentUpdates.plan(
            references: references,
            items: [item],
            confirmed: [:],
            reconciliationDates: [:],
            initialDate: now,
            reconcile: false,
            now: now
        )
        #expect(plan.signalsByWork[manga.id]?["nexustoons:rei-dos-saqueadores-de-tumba-fim-da-linha"]?.chapter == "Cap. 37")
    }

    @Test func refsToLoadFallsBackToSourceLanguageAndPrioritizesPreferredAndPrimary() throws {
        let astral = WorkSourceRef(sourceId: "astral", sourceName: "Astral", remoteUrl: "/a", title: "Obra", coverUrl: nil, languages: ["pt-BR"])
        let bato = WorkSourceRef(sourceId: "bato", sourceName: "Bato", remoteUrl: "/b", title: "Obra", coverUrl: nil, languages: ["pt-BR"])
        let lura = WorkSourceRef(sourceId: "lura", sourceName: "Lura", remoteUrl: "/l", title: "Obra", coverUrl: nil, languages: ["pt-BR"])
        let mangadex = WorkSourceRef(sourceId: "mangadex", sourceName: "MangaDex", remoteUrl: "/md", title: "Obra", coverUrl: nil, languages: ["pt-br"])
        let nexustoons = WorkSourceRef(sourceId: "nexustoons", sourceName: "NexusToons", remoteUrl: "rei", title: "Obra", coverUrl: nil, languages: [])

        let work = try #require(UnifiedWork(
            id: nexustoons.id,
            title: "Obra",
            coverUrl: nil,
            refs: [astral, bato, lura, mangadex, nexustoons]
        ))

        let primaryFirst = WorkLoader.refsToLoad(work: work, filter: .portuguese, preferredLanguage: "pt-BR", maxRefs: 4)
        #expect(primaryFirst.count == 4)
        #expect(primaryFirst.first?.sourceId == "nexustoons")

        let preferredFirst = WorkLoader.refsToLoad(work: work, filter: .portuguese, preferredLanguage: "pt-BR", preferredSourceId: "mangadex", maxRefs: 2)
        #expect(preferredFirst.map(\.sourceId) == ["mangadex", "nexustoons"])
    }

    @Test func delayedFirstSyncPublishesChaptersUploadedAfterFavoriteAt() throws {
        let context = try makeContext()
        let now = Date(timeIntervalSince1970: 1_796_326_200)
        let favoriteAt = now.addingTimeInterval(-2 * 86_400)
        let manga = Manga(sourceId: "s", remoteUrl: "/a", title: "Obra", isFavorite: true)
        manga.favoriteAt = favoriteAt
        manga.preferredLanguage = "pt-BR"
        context.insert(manga)

        let readBeforeSync = Chapter(mangaId: manga.id, remoteUrl: "/1", name: "Capítulo 1", chapterNumber: 1, orderIndex: 0, sourceId: "s", language: "pt-BR", mangaRemoteUrl: "/a")
        readBeforeSync.isRead = true
        context.insert(readBeforeSync)
        try context.save()

        var chapters = (1...36).map { number in
            SourceChapterItem(
                remoteUrl: "/\(number)",
                name: "Capítulo \(number)",
                chapterNumber: Double(number),
                orderIndex: number - 1,
                uploadDate: favoriteAt.addingTimeInterval(-Double(37 - number) * 86_400),
                language: "pt-BR",
                sourceId: "s",
                mangaRemoteUrl: "/a"
            )
        }
        chapters.append(SourceChapterItem(
            remoteUrl: "/37",
            name: "Capítulo 37",
            chapterNumber: 37,
            orderIndex: 36,
            uploadDate: now.addingTimeInterval(-7_200),
            language: "pt-BR",
            sourceId: "s",
            mangaRemoteUrl: "/a"
        ))

        let newIds = ChapterStore.sync(["pt-BR": chapters], manga: manga, context: context, now: now)
        #expect(newIds == [Chapter.storageId(mangaId: manga.id, sourceId: "s", remoteUrl: "/37")])

        let saved = ChapterStore.records(mangaId: manga.id, context: context)
        let byNumber = Dictionary(uniqueKeysWithValues: saved.map { ($0.chapterNumber, $0) })
        #expect(byNumber[1]?.dateFetch == favoriteAt)
        #expect(byNumber[36]?.dateFetch == favoriteAt)
        #expect(byNumber[37]?.dateFetch == now)

        let feedItems = UpdatesFeed.items(records: saved, favorites: [manga])
        #expect(feedItems.map(\.chapter.chapterNumber) == [37])
    }

    @Test func updatesFeedRecoversChaptersStampedAtFavoriteAtWithNewerUploadDate() async throws {
        let context = try makeContext()
        let now = Date()
        let favoriteAt = now.addingTimeInterval(-2 * 86_400)
        let recentUpload = now.addingTimeInterval(-7_200)
        let manga = Manga(sourceId: "s", remoteUrl: "/a", title: "Obra", isFavorite: true)
        manga.favoriteAt = favoriteAt
        manga.preferredLanguage = "pt-BR"
        context.insert(manga)

        let old = Chapter(mangaId: manga.id, remoteUrl: "/36", name: "Capítulo 36", chapterNumber: 36, orderIndex: 0, uploadDate: favoriteAt.addingTimeInterval(-86_400), sourceId: "s", language: "pt-BR", mangaRemoteUrl: "/a")
        old.dateFetch = favoriteAt
        let missed = Chapter(mangaId: manga.id, remoteUrl: "/37", name: "Capítulo 37", chapterNumber: 37, orderIndex: 1, uploadDate: recentUpload, sourceId: "s", language: "pt-BR", mangaRemoteUrl: "/a")
        missed.dateFetch = favoriteAt
        context.insert(old)
        context.insert(missed)
        try context.save()

        let entries = try await UpdatesFeed.load(container: context.container, since: now.addingTimeInterval(-90 * 86_400))
        #expect(entries.map(\.chapter.chapterNumber) == [37])
        #expect(entries.first?.date == recentUpload)
    }

    @Test func detailModelSyncsInitialBaselineWhileRemainingSourcesLoad() throws {
        let context = try makeContext()
        let refA = WorkSourceRef(sourceId: "a", sourceName: "A", remoteUrl: "/a", title: "Obra", coverUrl: nil, languages: ["pt-BR"])
        let refB = WorkSourceRef(sourceId: "b", sourceName: "B", remoteUrl: "/b", title: "Obra", coverUrl: nil, languages: ["en"])
        var work = UnifiedWork(ref: refA)
        work.merge(ref: refB, altTitles: [])

        let model = WorkDetailViewModel(work: work)
        func ch(_ n: Double, source: String, lang: String) -> SourceChapterItem {
            SourceChapterItem(remoteUrl: "/\(source)/\(n)", name: "Cap. \(n)", chapterNumber: n, orderIndex: Int(n), language: lang, sourceId: source, mangaRemoteUrl: "/\(source)")
        }

        var loadState = WorkLoadState(work: work)
        loadState.add(ref: refB, sourceLanguage: "en", detail: SourceMangaDetail(remoteUrl: "/b", title: "Obra"), chapters: [ch(1, source: "b", lang: "en")])
        model.apply(state: loadState, pendingSources: 1)

        _ = model.addToLibrary(existing: nil, flags: .globalDefault, categories: [], context: context)
        let savedManga = try #require(try context.fetch(FetchDescriptor<Manga>()).first)
        #expect(ChapterStore.records(mangaId: savedManga.id, context: context).count == 1)

        loadState.add(ref: refA, sourceLanguage: "pt-BR", detail: SourceMangaDetail(remoteUrl: "/a", title: "Obra"), chapters: [ch(1, source: "a", lang: "pt-BR"), ch(2, source: "a", lang: "pt-BR")])
        model.apply(state: loadState, pendingSources: 0)
        model.syncLibrary(savedManga, context: context)

        let records = ChapterStore.records(mangaId: savedManga.id, context: context)
        #expect(records.count == 3)
        #expect(UpdatesFeed.items(records: records, favorites: [savedManga]).isEmpty)

        let newIds = ChapterStore.sync(["pt-BR": [ch(1, source: "a", lang: "pt-BR"), ch(2, source: "a", lang: "pt-BR"), ch(3, source: "a", lang: "pt-BR")]], manga: savedManga, context: context, now: Date().addingTimeInterval(600))
        #expect(newIds.count == 1)
    }

}

@MainActor
private final class QueryProbe {
    var numbers: [Double] = []

    func wait(for expected: [Double]) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while numbers != expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(numbers == expected)
    }
}

private struct ChapterQueryProbe: View {
    @Query(sort: \Chapter.chapterNumber) private var records: [Chapter]
    let probe: QueryProbe

    var body: some View {
        Color.clear.onChange(of: records.map(\.chapterNumber), initial: true) { _, numbers in
            probe.numbers = numbers
        }
    }
}
