import Foundation
import Testing
@testable import MihonReader

@MainActor
struct CatalogPresentationTests {
    @Test func popularIgnoresNonNativeSourcesAndReplacesAtMostTwoLeaders() async throws {
        let dex = PresentationSource(id: "mangadex")
        let other = PresentationSource(id: "outra-fonte")
        let original = (0..<9).map { dex.item("original-\($0)") }
        let next = (0..<9).map { dex.item("novo-\($0)") }
        await dex.responses.setPopular([original, next])
        await other.responses.setPopular([[other.item("inesperado")]])
        let feed = CatalogFeed(testSources: [other, dex])

        feed.reset(filter: .all, mode: .popular)
        try await waitUntil { feed.works.count == original.count }
        #expect(feed.totalSources == 1)
        #expect(feed.popularSourceName == dex.name)
        #expect(await other.responses.popularRequests == 0)
        #expect(feed.works.map(\.id) == original.map(\.id))

        feed.refresh()
        #expect(feed.isRefreshing)
        #expect(feed.works.map(\.id) == original.map(\.id))
        try await waitUntil { !feed.isRefreshing }

        let leaders = feed.works.prefix(9).map(\.id)
        #expect(Array(leaders.prefix(7)) == original.prefix(7).map(\.id))
        #expect(Set(leaders.suffix(2)) == Set(next.prefix(2).map(\.id)))
        #expect(Set(feed.works.map(\.id)).count == feed.works.count)
        #expect(feed.checkedSources == 1)

        feed.reset(filter: .all, mode: .popular, sourceId: other.id)
        try await waitUntil { feed.works.first?.refs.first?.sourceId == other.id }
        #expect(feed.popularSourceName == other.name)
    }

    @Test func popularInterleavesNexusToonsAndMangaDexRankings() async throws {
        let nexus = PresentationSource(id: "nexustoons")
        let dex = PresentationSource(id: "mangadex")
        let nexusItems = (0..<3).map { nexus.item("nexus-\($0)") }
        let dexItems = (0..<3).map { dex.item("dex-\($0)") }
        await nexus.responses.setPopular([nexusItems])
        await dex.responses.setPopular([dexItems])
        let feed = CatalogFeed(testSources: [dex, nexus])

        feed.reset(filter: .all, mode: .popular)
        try await waitUntil { feed.works.count == 6 && !feed.isLoading }
        #expect(feed.totalSources == 2)
        #expect(feed.works.map(\.id) == zip(nexusItems, dexItems).flatMap { [$0.id, $1.id] })
    }

    @Test func recentPublishesDatedWorksWhileAnUndatedSourceIsStillLoading() async throws {
        let first = PresentationSource(id: UUID().uuidString)
        let slow = PresentationSource(id: UUID().uuidString)
        let dated = first.item("datado", date: Date(timeIntervalSinceNow: -3_600))
        let newer = slow.item("mais-novo", date: Date(timeIntervalSinceNow: -60))
        await first.responses.setLatest([.init(items: [dated], hasNextPage: false)])
        await slow.responses.setLatest([
            .init(items: [slow.item("sem-data")], hasNextPage: true),
            .init(items: [newer], hasNextPage: false)
        ], holdSecondPage: true)
        let feed = CatalogFeed(testSources: [first, slow])
        feed.reset(filter: .all, mode: .latest)

        try await waitUntil { feed.works.first?.id == dated.id && feed.inFlight == 1 }
        #expect(feed.checkedSources == 2)
        await slow.responses.releaseSecondPage()
        try await waitUntil { feed.works.map(\.id).prefix(2).elementsEqual([newer.id, dated.id]) }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        try #require(condition())
    }
}

private final class PresentationSource: MangaSource {
    let id: String
    var name: String { id }
    let language = "all"
    let baseUrl = ""
    let responses = Responses()
    private let namespace = UUID().uuidString

    init(id: String) { self.id = id }

    func item(_ title: String, date: Date? = nil) -> SourceMangaItem {
        SourceMangaItem(
            sourceId: id, remoteUrl: "\(namespace)-\(title)", title: title, coverUrl: nil,
            hasFullMetadata: true, latestChapterDate: date
        )
    }

    func fetchPopular(page: Int) async throws -> SourceMangaPage { await responses.popular() }
    func fetchLatest(page: Int) async throws -> SourceMangaPage { try await responses.latest(page) }
    func search(query: String, page: Int) async throws -> SourceMangaPage { .empty }
    func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        throw URLError(.resourceUnavailable)
    }
    func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] { [] }

    actor Responses {
        private var popularPages: [[SourceMangaItem]] = []
        private var latestPages: [SourceMangaPage] = []
        private var holdSecondPage = false
        private(set) var popularRequests = 0

        func setPopular(_ pages: [[SourceMangaItem]]) { popularPages = pages }
        func setLatest(_ pages: [SourceMangaPage], holdSecondPage: Bool = false) {
            latestPages = pages
            self.holdSecondPage = holdSecondPage
        }
        func releaseSecondPage() { holdSecondPage = false }

        func popular() -> SourceMangaPage {
            popularRequests += 1
            return SourceMangaPage(items: popularPages.isEmpty ? [] : popularPages.removeFirst(), hasNextPage: false)
        }
        func latest(_ page: Int) async throws -> SourceMangaPage {
            while page == 2 && holdSecondPage { try await Task.sleep(for: .milliseconds(15)) }
            return latestPages.indices.contains(page - 1) ? latestPages[page - 1] : .empty
        }
    }
}
