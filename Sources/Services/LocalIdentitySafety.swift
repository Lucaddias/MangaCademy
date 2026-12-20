import Foundation
import SwiftData

/// A tela de detalhes usa um único ID para progresso e downloads.
enum LocalIdentitySafety {
    /// Reutiliza o índice de obras salvas durante a vida do feed.
    final class Gate {
        private let context: ModelContext
        private let mangaIDsByIdentity: [String: Set<String>]?

        init(context: ModelContext) {
            self.context = context
            mangaIDsByIdentity = try? LocalIdentitySafety.mangaIdentityIndex(context: context)
        }

        func decide(_ identities: Set<String>) -> IdentityMergeDecision {
            guard let mangaIDsByIdentity else { return .deny }
            return LocalIdentitySafety.decision(identities, context: context, mangaIDsByIdentity: mangaIDsByIdentity)
        }
    }

    static func decision(_ identities: Set<String>, context: ModelContext, downloads: DownloadStore = .shared) -> IdentityMergeDecision {
        guard let mangaIDsByIdentity = try? mangaIdentityIndex(context: context) else { return .deny }
        return decision(identities, context: context, downloads: downloads, mangaIDsByIdentity: mangaIDsByIdentity)
    }

    private static func decision(
        _ identities: Set<String>,
        context: ModelContext,
        downloads: DownloadStore = .shared,
        mangaIDsByIdentity: [String: Set<String>]
    ) -> IdentityMergeDecision {
        let ids = Array(identities)
        guard !ids.isEmpty else { return .deny }
        do {
            var matchingMangaIDs = Set(identities.flatMap { mangaIDsByIdentity[$0] ?? [] })
            // Captura obras salvas durante a vida do feed sem reler a biblioteca inteira.
            let directlyMatching = try context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { ids.contains($0.id) }))
            matchingMangaIDs.formUnion(directlyMatching.map(\.id))
            guard matchingMangaIDs.count <= 1,
                  matchingMangaIDs.first.map(identities.contains) ?? true else { return .deny }

            // Progresso, histórico e downloads são indexados pelo ID da obra. Uma única identidade
            // com estado local pode receber as outras fontes, desde que vire o ID do grupo (a tela
            // continua lendo os mesmos registros). Duas ou mais com estado próprio não podem ser
            // combinadas: a tela só mostraria uma delas.
            let stateful = try identitiesWithLocalState(ids, context: context, downloads: downloads)
            if let saved = matchingMangaIDs.first {
                // A obra salva manda; estado em outra identidade ficaria escondido.
                guard stateful.isSubset(of: [saved]) else { return .deny }
                return .allow(preferredID: saved)
            }
            guard stateful.count <= 1 else { return .deny }
            return .allow(preferredID: stateful.first)
        } catch {
            // Falha ao consultar dados não deve permitir uma fusão que os oculte.
            return .deny
        }
    }

    /// Identidades com capítulo lido/marcado/iniciado, histórico ou download.
    private static func identitiesWithLocalState(_ ids: [String], context: ModelContext, downloads: DownloadStore) throws -> Set<String> {
        var result = Set<String>()
        let chapters = try context.fetch(FetchDescriptor<Chapter>(predicate: #Predicate { ids.contains($0.mangaId) }))
        for chapter in chapters where chapter.isRead || chapter.isBookmarked || chapter.lastPageRead > 0 || chapter.lastReadDate != nil {
            result.insert(chapter.mangaId)
        }
        var history = FetchDescriptor<HistoryEntry>(predicate: #Predicate { ids.contains($0.mangaId) })
        history.propertiesToFetch = [\.mangaId]
        result.formUnion(try context.fetch(history).map(\.mangaId))
        for id in ids where FileManager.default.fileExists(atPath: downloads.mangaDirectory(mangaId: id).path) {
            result.insert(id)
        }
        return result
    }

    private static func mangaIdentityIndex(context: ModelContext) throws -> [String: Set<String>] {
        let mangas = try context.fetch(FetchDescriptor<Manga>())
        var index: [String: Set<String>] = [:]
        for manga in mangas {
            let identities = Set([manga.id] + UnifiedWork.refs(fromJSON: manga.sourcesJSON).map(\.id))
            for identity in identities { index[identity, default: []].insert(manga.id) }
        }
        return index
    }

    static func canMerge(_ identities: Set<String>, context: ModelContext, downloads: DownloadStore = .shared) -> Bool {
        if case .allow = decision(identities, context: context, downloads: downloads) { return true }
        return false
    }
}
