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
    private let isMixedOverride: Bool?

    init(source: MangaSource, isMixed: Bool? = nil) {
        self.source = source
        self.isMixedOverride = isMixed
    }

    private var isMixedSource: Bool {
        isMixedOverride ?? SourceRouter.shared.isMixed(source.id)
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
        let verifyMixed = isMixedSource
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

                    var items = result.items.filter { !ContentFilter.isAdult(genres: $0.genres) }
                    if verifyMixed && !items.isEmpty {
                        items = await verifyMixedMetadata(items)
                        guard current == generation, !Task.isCancelled else { return }
                    }

                    let known = Set(works.map(\.id))
                    let fallback = source.language == "all" ? [] : [source.language]
                    let new = items.compactMap { item -> UnifiedWork? in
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

    private func verifyMixedMetadata(_ items: [SourceMangaItem]) async -> [SourceMangaItem] {
        var resolved: [SourceMangaItem?] = items.map { $0 }
        var toFetch: [(index: Int, item: SourceMangaItem)] = []

        for (index, item) in items.enumerated() {
            var current = item
            if let cached = MetadataCache.shared.entry(for: item.id) {
                current.altTitles = Self.unique(current.altTitles + cached.altTitles)
                current.genres = Self.unique(current.genres + cached.genres)
                if current.coverUrl == nil { current.coverUrl = cached.coverUrl }
                current.hasFullMetadata = true
            }
            if ContentFilter.isAdult(genres: current.genres) {
                resolved[index] = nil
            } else if !current.hasFullMetadata {
                resolved[index] = current
                toFetch.append((index, current))
            } else {
                resolved[index] = current
            }
        }

        guard !toFetch.isEmpty else { return resolved.compactMap { $0 } }

        let source = self.source
        await withTaskGroup(of: (Int, SourceMangaItem?).self) { group in
            var nextIndex = 0
            let maxConcurrent = 4
            while nextIndex < min(maxConcurrent, toFetch.count) {
                let entry = toFetch[nextIndex]
                nextIndex += 1
                group.addTask {
                    let verified = await Self.verifyItem(entry.item, source: source)
                    return (entry.index, verified)
                }
            }
            while let (index, verified) = await group.next() {
                resolved[index] = verified
                if !Task.isCancelled, nextIndex < toFetch.count {
                    let entry = toFetch[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let verified = await Self.verifyItem(entry.item, source: source)
                        return (entry.index, verified)
                    }
                }
            }
        }

        return resolved.compactMap { $0 }
    }

    nonisolated private static func verifyItem(_ item: SourceMangaItem, source: MangaSource) async -> SourceMangaItem? {
        guard !Task.isCancelled else { return nil }
        let detail = await withTimeout(8) { try await source.fetchMetadata(remoteUrl: item.remoteUrl) }
        var updated = item
        if let detail {
            updated.altTitles = unique(item.altTitles + detail.altTitles)
            updated.genres = unique(item.genres + detail.genres)
            if updated.coverUrl == nil { updated.coverUrl = detail.coverUrl }
            updated.hasFullMetadata = true
            MetadataCache.shared.store(
                refId: updated.id,
                altTitles: updated.altTitles,
                genres: updated.genres,
                coverUrl: updated.coverUrl,
                coverHash: MetadataCache.shared.entry(for: updated.id)?.hash
            )
        }
        return ContentFilter.isAdult(genres: updated.genres) ? nil : updated
    }

    nonisolated private static func unique(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}
