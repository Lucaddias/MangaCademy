import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class BrowseViewModel {
    let sourceSettings = SourceSettings.shared
    let feed = CatalogFeed()
    var sort: CatalogSort = .popular
    var searchText = ""
    private(set) var activeQuery: String?

    /// Até 3 obras do índice local para o texto digitado, a mais provável primeiro.
    private(set) var suggestions: [CatalogSuggestion] = []
    private var suggestionTask: Task<Void, Never>?

    func submitSearch() {
        let query = searchText.trimmed
        activeQuery = query.isEmpty ? nil : query
        clearSuggestions()
    }

    /// Carrega o índice de títulos antes da primeira letra, para a sugestão não esperar a descompressão.
    func preloadSuggestions() {
        Task { _ = await CatalogSearchIndex.shared() }
    }

    /// Recalcula as sugestões a cada letra. A busca anterior é cancelada; o índice roda fora da thread principal.
    func updateSuggestions(preferred: LanguageFilter) {
        suggestionTask?.cancel()
        let query = searchText
        let normalized = CatalogSearchIndex.normalize(query)
        guard normalized.filter({ $0 != " " }).count >= CatalogSearchIndex.minimumQueryLength,
              query.trimmed != activeQuery else {
            suggestions = []
            return
        }
        let language: String? = preferred == .all ? nil : preferred.rawValue
        suggestionTask = Task { [weak self] in
            guard let index = await CatalogSearchIndex.shared() else { return }
            let search = Task.detached(priority: .userInitiated) {
                index.suggestions(for: query, limit: 3, preferredLanguage: language)
            }
            let result = await withTaskCancellationHandler {
                await search.value
            } onCancel: {
                search.cancel()
            }
            guard !Task.isCancelled, let self, self.searchText == query else { return }
            self.suggestions = result
        }
    }

    func clearSuggestions() {
        suggestionTask?.cancel()
        suggestions = []
    }

    /// Toque numa sugestão: busca pelo título dela em todas as fontes.
    func choose(_ suggestion: CatalogSuggestion) {
        searchText = suggestion.title
        submitSearch()
    }

    func clearSearchIfNeeded() -> Bool {
        guard searchText.trimmed.isEmpty, activeQuery != nil else { return false }
        activeQuery = nil
        return true
    }

    func selectedSource(id: String) -> MangaSource? {
        id.isEmpty ? nil : available(id)
    }

    private func available(_ id: String) -> MangaSource? {
        guard let source = SourceRouter.shared.getSource(id: id),
              sourceSettings.isEnabled(source) else { return nil }
        return source
    }

    func quickSources(selected: MangaSource?, featuredIDs: [String]) -> [MangaSource] {
        let featuredSet = Set(featuredIDs)
        var sources = featuredIDs.compactMap { available($0) }
        let pinned = sourceSettings.pinnedSources
            .filter { !featuredSet.contains($0) }
            .compactMap { available($0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        sources.append(contentsOf: pinned)
        if let selected, !sources.contains(where: { $0.id == selected.id }) {
            sources.append(selected)
        }
        return sources
    }

    func reload(sourceId: String?, context: ModelContext, refresh: Bool = false) {
        let safety = LocalIdentitySafety.Gate(context: context)
        feed.canMergeIdentities = { identities in safety.decide(identities) }
        feed.onLatestPage = { items in LibraryUpdater.shared.observeRecent(items, context: context) }
        let mode: CatalogFeed.Mode
        if let activeQuery {
            mode = .search(activeQuery)
        } else {
            mode = sort == .popular ? .popular : .latest
        }
        feed.reset(filter: .all, mode: mode, sourceId: sourceId, refresh: refresh)
    }
}
