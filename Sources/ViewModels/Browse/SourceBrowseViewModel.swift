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
    private var activeTask: Task<Void, Never>?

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
        activeTask?.cancel()
        activeTask = nil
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
        let current = generation
        let query = activeQuery
        let mode = mode
        activeTask = Task { @MainActor in
            defer {
                if current == generation { isLoading = false }
            }
            var candidatePage = page + 1
            var emptyPagesSkipped = 0

            while current == generation {
                do {
                    let result: SourceMangaPage
                    if let query {
                        result = try await source.search(query: query, page: candidatePage)
                    } else if mode == .latest {
                        result = try await source.fetchLatest(page: candidatePage)
                    } else {
                        result = try await source.fetchPopular(page: candidatePage)
                    }
                    guard current == generation, !Task.isCancelled else { return }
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
                        if known.contains(work.id) || work.isAdult { return nil }
                        return work
                    }
                    works += new
                    page = candidatePage
                    let moreAvailable = result.hasNextPage
                    hasNext = moreAvailable

                    // Se toda a página foi bloqueada pelo filtro +18 e houver mais páginas, avança até 3.
                    if new.isEmpty, moreAvailable, emptyPagesSkipped < 3 {
                        emptyPagesSkipped += 1
                        candidatePage += 1
                        continue
                    }
                    break
                } catch {
                    guard current == generation, !Task.isCancelled else { return }
                    self.error = error
                    hasNext = false
                    break
                }
            }
        }
    }
}
