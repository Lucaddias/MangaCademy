import Foundation

/// O catálogo é um sinal de mudança. A lista completa da obra confirma os capítulos.
enum LibraryRecentUpdates {
    struct Signal: Codable, Equatable, Sendable {
        let chapter: String?
        let date: Date?

        init?(_ item: SourceMangaItem) {
            chapter = item.latestChapterName?.trimmed.nilIfEmpty
            date = item.latestChapterDate
            if chapter == nil && date == nil { return nil }
        }

        init?(_ summary: SourceChapterSummary) {
            chapter = summary.latestChapterName?.trimmed.nilIfEmpty
            date = summary.latestChapterDate
            if chapter == nil && date == nil { return nil }
        }

        func matches(_ chapters: [SourceChapterItem]) -> Bool {
            let number = chapter.map(ChapterNumberParser.parse) ?? -1
            if number >= 0, chapters.contains(where: { $0.chapterNumber == number }) { return true }
            if let date, let newest = chapters.compactMap(\.uploadDate).max() {
                return newest >= date.addingTimeInterval(-60)
            }
            if let chapter {
                return chapters.contains { $0.name.caseInsensitiveCompare(chapter) == .orderedSame }
            }
            return false
        }
    }

    struct Discovery: Sendable {
        let sourceID: String
        let sourceName: String
        var items: [SourceMangaItem] = []
        var failure: String?
    }

    struct Plan {
        var signalsByWork: [String: [String: Signal]] = [:]
        var reconcile: Set<String> = []
    }

    static func plan(
        references: [String: Set<String>],
        items: [SourceMangaItem],
        confirmed: [String: [String: Signal]],
        reconciliationDates: [String: Date],
        initialDate: Date,
        reconcile: Bool,
        now: Date
    ) -> Plan {
        var owners: [String: Set<String>] = [:]
        for (workID, refs) in references {
            for ref in refs { owners[ref, default: []].insert(workID) }
        }
        var plan = Plan()
        var seen = Set<String>()
        for item in items {
            guard let workIDs = owners[item.id], let signal = Signal(item), seen.insert(item.id).inserted else { continue }
            for workID in workIDs {
                let previous = confirmed[workID]?[item.id]
                if previous == signal { continue }
                if let old = previous?.date, let new = signal.date, new < old { continue }
                plan.signalsByWork[workID, default: [:]][item.id] = signal
            }
        }
        if reconcile {
            let deadline = now.addingTimeInterval(-7 * 86_400)
            let due = references.keys.filter { id in
                plan.signalsByWork[id] == nil && (reconciliationDates[id] ?? initialDate) <= deadline
            }.sorted { a, b in
                let aDate = reconciliationDates[a] ?? initialDate
                let bDate = reconciliationDates[b] ?? initialDate
                return aDate == bDate ? a < b : aDate < bDate
            }
            plan.reconcile = Set(due.prefix(4))
        }
        return plan
    }

    static func discover(_ sourceIDs: [String], since: Date? = nil) async -> [Discovery] {
        var results: [Discovery] = []
        for groupStart in stride(from: 0, to: sourceIDs.count, by: 4) {
            guard !Task.isCancelled else { break }
            let slice = sourceIDs[groupStart..<min(groupStart + 4, sourceIDs.count)]
            await withTaskGroup(of: Discovery.self) { group in
                for id in slice { group.addTask { await discover(sourceID: id, since: since) } }
                for await result in group { results.append(result) }
            }
        }
        return results
    }

    private static func discover(sourceID: String, since: Date?) async -> Discovery {
        guard let source = SourceRouter.shared.getSource(id: sourceID) else {
            return Discovery(sourceID: sourceID, sourceName: sourceID, failure: "Fonte indisponível")
        }
        var result = Discovery(sourceID: sourceID, sourceName: source.name)
        let maxPages = since == nil ? 2 : 4
        do {
            for page in 1...maxPages {
                try Task.checkCancellation()
                let response = try await source.fetchLatest(page: page)
                result.items.append(contentsOf: response.items)
                if !response.hasNextPage || response.items.isEmpty { break }
                if let since, page >= 2,
                   let oldestOnPage = response.items.compactMap(\.latestChapterDate).min(),
                   oldestOnPage <= since { break }
            }
        } catch {
            result.failure = error.localizedDescription
        }
        return result
    }
}
