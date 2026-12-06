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

    func selectedSource(id: String, includeNsfw: Bool) -> MangaSource? {
        id.isEmpty ? nil : available(id, includeNsfw: includeNsfw)
    }

    private func available(_ id: String, includeNsfw: Bool) -> MangaSource? {
        guard let source = SourceManager.shared.getSource(id: id),
              sourceSettings.isEnabled(source),
              includeNsfw || !SourceManager.shared.isNsfw(id) else { return nil }
        return source
    }

    func quickSources(selected: MangaSource?, featuredID: String, includeNsfw: Bool) -> [MangaSource] {
        let pinned = sourceSettings.pinnedSources
            .filter { $0 != featuredID }
            .compactMap { available($0, includeNsfw: includeNsfw) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        var sources = available(featuredID, includeNsfw: includeNsfw).map { [$0] } ?? []
        sources.append(contentsOf: pinned)
        if let selected, !sources.contains(where: { $0.id == selected.id }) {
            sources.append(selected)
        }
        return sources
    }

    func reload(sourceId: String?, includeNsfw: Bool, context: ModelContext) {
        let safety = LocalIdentitySafety.Gate(context: context)
        feed.canMergeIdentities = { identities in safety.decide(identities) }
        feed.onLatestPage = { items in LibraryUpdater.shared.observeRecent(items, context: context) }
        let mode: CatalogFeed.Mode
        if let activeQuery {
            mode = .search(activeQuery)
        } else {
            mode = sort == .popular ? .popular : .latest
        }
        feed.reset(filter: .all, mode: mode, includeNsfw: includeNsfw, sourceId: sourceId)
    }
}
