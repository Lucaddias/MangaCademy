import Observation
import SwiftData

@MainActor
@Observable
final class HistoryViewModel {
    private(set) var resumed: HistoryResume.Resumed?
    private(set) var errorMessage: String?

    func resume(_ entry: HistoryEntry, context: ModelContext) async {
        do {
            resumed = try await HistoryResume.resume(entry, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Abre a obra da biblioteca ou recupera os dados da obra pelo histórico.
    static func work(for entry: HistoryEntry, favorites: [Manga]) -> UnifiedWork? {
        if let manga = favorites.first(where: { $0.id == entry.mangaId }) {
            return UnifiedWork(libraryManga: manga)
        }
        return UnifiedWork(storedId: entry.mangaId, title: entry.mangaTitle, coverUrl: entry.coverUrl)
    }

    static func delete(_ entries: [HistoryEntry], context: ModelContext) {
        for entry in entries { context.delete(entry) }
        try? context.save()
    }
}
