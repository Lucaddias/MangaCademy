import Foundation

enum PopularCatalogOrder {
    static let firstWorks = 9

    static func ranked(_ works: [UnifiedWork], positions: [String: Int]) -> [UnifiedWork] {
        let ranked: [(work: UnifiedWork, position: Int)] = works.map { work in
            let position = work.refs.compactMap { positions[$0.id] }.min() ?? Int.max
            return (work, position)
        }
        return ranked.sorted { lhs, rhs in
            lhs.position == rhs.position ? lhs.work.id < rhs.work.id : lhs.position < rhs.position
        }.map(\.work)
    }

    /// Atualiza os cards no lugar e encaixa novas obras sem deslocar a grade inteira.
    static func reconcile(
        displayed: [UnifiedWork], ranked: [UnifiedWork], blockedRefs: Set<String>, replacements: Int
    ) -> [UnifiedWork] {
        var freshByRef: [String: UnifiedWork] = [:]
        for work in ranked {
            for ref in work.refs { freshByRef[ref.id] = work }
        }
        var retainedIDs = Set<String>()
        var retained = displayed.compactMap { old -> UnifiedWork? in
            guard !old.refs.contains(where: { blockedRefs.contains($0.id) }) else { return nil }
            let work = old.refs.lazy.compactMap { freshByRef[$0.id] }.first ?? old
            return retainedIDs.insert(work.id).inserted ? work : nil
        }
        if replacements > 0 {
            let leaders = ranked.prefix(firstWorks)
            let leaderIDs = Set(leaders.map(\.id))
            let displayedLeaders = Set(retained.prefix(firstWorks).map(\.id))
            let challengers = leaders.filter { !displayedLeaders.contains($0.id) }
            let slots = retained.indices.prefix(firstWorks).reversed().filter { !leaderIDs.contains(retained[$0].id) }
            var promoted = Set<String>()
            for (slot, work) in zip(slots, challengers.prefix(replacements)) {
                retained[slot] = work
                promoted.insert(work.id)
            }
            retained = retained.enumerated().filter { $0.offset < firstWorks || !promoted.contains($0.element.id) }.map(\.element)
            retainedIDs = Set(retained.map(\.id))
        }
        return retained + ranked.filter { retainedIDs.insert($0.id).inserted }
    }
}
