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

    func submitSearch() {
        let query = searchText.trimmed
        activeQuery = query.isEmpty ? nil : query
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
