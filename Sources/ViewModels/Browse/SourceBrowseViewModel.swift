import Foundation
import Observation

enum CatalogSort: String, CaseIterable, Identifiable {
    case popular = "Populares"
    case latest = "Recentes"
    var id: String { rawValue }
}

@MainActor
@Observable
final class SourceBrowseViewModel {
    let source: MangaSource
    var mode: CatalogSort = .popular
    var searchText = ""
    private(set) var activeQuery: String?
    private(set) var works: [UnifiedWork] = []
    private(set) var hasNext = true
    private(set) var isLoading = false
    private(set) var error: Error?
    var onLatestPage: (([SourceMangaItem]) -> Void)?

    private var page = 0
    private var generation = 0

    init(source: MangaSource) {
        self.source = source
    }

    var isBlocked: Bool {
        if case .blocked? = error as? HTTPError { return true }
        return false
    }

    func submitSearch() {
        let query = searchText.trimmed
        activeQuery = query.isEmpty ? nil : query
        reset()
    }

    func searchTextChanged() {
        if searchText.trimmed.isEmpty && activeQuery != nil {
            activeQuery = nil
            reset()
        }
    }

    func appear() {
        SourceSettings.shared.lastUsedSource = source.id
        if works.isEmpty { reset() }
    }

    func reset() {
        generation += 1
        works = []
        page = 0
        hasNext = true
        error = nil
        isLoading = false
        loadMore()
    }

    func loadMore() {
        guard hasNext, !isLoading else { return }
        isLoading = true
        let next = page + 1
        let current = generation
        let query = activeQuery
        let mode = mode
        Task { @MainActor in
            do {
                let result: SourceMangaPage
                if let query {
                    result = try await source.search(query: query, page: next)
                } else if mode == .latest {
                    result = try await source.fetchLatest(page: next)
                } else {
                    result = try await source.fetchPopular(page: next)
                }
                guard current == generation else { return }
                if query == nil, mode == .latest { onLatestPage?(result.items) }
                let known = Set(works.map(\.id))
                let fallback = source.language == "all" ? [] : [source.language]
                let new = result.items.compactMap { item -> UnifiedWork? in
                    let ref = WorkSourceRef(
                        sourceId: source.id, sourceName: source.name, remoteUrl: item.remoteUrl, title: item.title,
                        coverUrl: item.coverUrl, languages: item.languages.isEmpty ? fallback : item.languages
                    )
                    var work = UnifiedWork(ref: ref, altTitles: item.altTitles, genres: item.genres)
                    work.noteLatestChapter(name: item.latestChapterName, date: item.latestChapterDate)
                    if known.contains(work.id) || (Preferences.blockAdultTags && work.isAdult) { return nil }
                    return work
                }
                works += new
                page = next
                hasNext = result.hasNextPage && !result.items.isEmpty
            } catch {
                guard current == generation else { return }
                self.error = error
                hasNext = false
            }
            isLoading = false
        }
    }
}
