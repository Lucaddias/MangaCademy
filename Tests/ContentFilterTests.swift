import Foundation
import Testing
@testable import MihonReader

struct ContentFilterTests {
    @Test func blocksAdultTagsUsedBySites() {
        for tag in ["Adult", "Adulto", "+18", "Mature", "Smut", "Hentai", "Erótico", "Sexual Violence",
                    "Manhwa 18+", "Adulto (+18)", "R-18", "Content Rating: mature",
                    "Lolicon", "Shotacon", "Futanari", "BDSM", "Netorare", "Sexo a três",
                    "Pornhwa", "Explicit", "Sem Censura", "Only Adults", "Uncensored", "XXX", "R-18G"] {
            #expect(ContentFilter.isAdultTag(tag), "\(tag) deveria ser adulta")
        }
        #expect(ContentFilter.shouldBlock(genres: ["Action", "Adult"]))
        #expect(!ContentFilter.shouldBlock(genres: ["Action", "Romance"]))
    }

    @Test func genreTagsCountsExcludesAdultTags() {
        let counts = GenreTags.counts([["Action", "Adult", "Smut", "Drama", "+18"]])
        let keys = counts.map(\.key)
        #expect(keys.contains("action"))
        #expect(keys.contains("drama"))
        #expect(!counts.contains { ContentFilter.isAdultTag($0.label) || ContentFilter.isAdultTag($0.key) })
    }

    @Test func keepsCommonGenres() {
        for tag in ["Vida Adulta", "Ecchi", "Romance", "Drama", "Content Rating: restricted", "Shounen", "2018",
                    "Harem", "Yuri", "Incest", "Big Breast", "Female Only"] {
            #expect(!ContentFilter.isAdultTag(tag), "\(tag) não deveria ser adulta")
        }
    }

    @Test func adultSourceNames() {
        #expect(ContentFilter.isAdultSourceName("Manhwa18TX"))
        #expect(ContentFilter.isAdultSourceName("Hentai20 (Unoriginal)"))
        #expect(!ContentFilter.isAdultSourceName("ManhwaBuddy"))
        #expect(!ContentFilter.isAdultSourceName("Read Solo Leveling Manga Manhwa Online"))
    }

    @Test func mixedSourceWithAdultNameCountsAsNsfw() {
        let mixed = SourceDefinition(id: "x", name: "Manhwa18TX", lang: "en", baseUrl: "https://example.com", tier: .theme, contentWarning: "MIXED", engine: SourceEngineConfig(type: "madara"))
        let safe = SourceDefinition(id: "y", name: "Manga18 Scan", lang: "en", baseUrl: "https://example.com", tier: .theme, contentWarning: "SAFE", engine: SourceEngineConfig(type: "madara"))
        #expect(mixed.isNsfw)
        #expect(!safe.isNsfw)
    }

    /// Sites +18 (ex.: Inkapk) não põem tag adulta nas obras: a obra conta como adulta pela fonte.
    @Test func worksOnlyFromAdultSourcesAreAdult() {
        var merger = WorkMerger()
        merger.add(SourceMangaItem(sourceId: "ky-nsfw", remoteUrl: "/obras/frequency/", title: "Frequency", coverUrl: nil),
                   sourceName: "Inkapk", adultSource: true)
        #expect(merger.works[0].isAdult)
        #expect(merger.works[0].onlyAdultSources)
        #expect(merger.adultCount == 1)

        // A mesma obra numa fonte comum deixa de contar como adulta
        merger.add(SourceMangaItem(sourceId: "ky-safe", remoteUrl: "/manga/frequency/", title: "Frequency", coverUrl: nil),
                   sourceName: "Comum")
        #expect(merger.works.count == 1)
        #expect(!merger.works[0].isAdult)
        #expect(merger.adultCount == 0)

        // Tag adulta continua valendo mesmo com fonte comum
        merger.add(SourceMangaItem(sourceId: "ky-safe", remoteUrl: "/manga/outra/", title: "Outra", coverUrl: nil, genres: ["Smut"]),
                   sourceName: "Comum")
        #expect(merger.works[1].isAdult)
        #expect(!merger.works[1].onlyAdultSources)
        #expect(merger.adultCount == 1)
    }

    @Test func mangaBallMarksEighteenPlusTitles() {
        let source = MangaBallSource(id: "b", name: "Manga Ball", language: "en", baseUrl: "https://mangaball.com", config: SourceEngineConfig(type: "mangaball"))
        let adult = source.makeDetail(["id": "1", "name": "Obra", "tags": [["name": "Drama"]], "is18plus": true])
        let regular = source.makeDetail(["id": "2", "name": "Outra", "tags": [["name": "Drama"]], "is18plus": false])
        #expect(ContentFilter.isAdult(genres: adult?.genres ?? []))
        #expect(!ContentFilter.isAdult(genres: regular?.genres ?? []))
    }

    @MainActor
    @Test func workDetailViewModelHidesChaptersForAdultWork() {
        let ref = WorkSourceRef(sourceId: "s1", sourceName: "S1", remoteUrl: "/1", title: "Obra +18", coverUrl: nil, languages: ["pt-BR"])
        let work = UnifiedWork(ref: ref, genres: ["Adult"])
        let model = WorkDetailViewModel(work: work)
        var state = WorkLoadState(work: work)
        state.add(
            ref: ref,
            sourceLanguage: "pt-BR",
            detail: SourceMangaDetail(remoteUrl: "/1", title: "Obra +18", genres: ["Adult"]),
            chapters: [SourceChapterItem(remoteUrl: "/c1", name: "Cap 1", chapterNumber: 1, orderIndex: 0, language: "pt-BR", sourceId: "s1", mangaRemoteUrl: "/1")]
        )
        model.apply(state: state, pendingSources: 0)
        #expect(model.isAdult)
        #expect(model.chapters.isEmpty)
    }
}
