import Foundation
import SwiftData

/// Ações sobre obras da biblioteca usadas em mais de uma tela.
@MainActor
enum LibraryActions {
    static func removeFromLibrary(_ manga: Manga, context: ModelContext) {
        removeFromLibrary([manga], context: context)
    }

    static func removeFromLibrary(_ mangas: [Manga], context: ModelContext) {
        let removed = mangas.filter(\.isFavorite)
        for manga in mangas {
            manga.isFavorite = false
            manga.favoriteAt = nil
            if DownloadSettings.shared.deleteOnRemoveFromLibrary {
                DownloadManager.shared.cancel(mangaId: manga.id)
                DownloadStore.shared.deleteManga(mangaId: manga.id)
                NotificationCenter.default.post(name: .downloadsChanged, object: nil)
            }
        }
        #if NEXUS_INTEGRATION
        if (try? context.save()) != nil {
            let nexus = NexusConnection.shared
            nexus.favorite(false, works: removed.map(NexusConnection.Work.init))
        }
        #else
        try? context.save()
        #endif
    }

    /// Categorias de uma obra recém-adicionada, segundo o ajuste "categoria padrão".
    /// Devolve true quando é preciso perguntar ao usuário.
    static func applyDefaultCategory(to manga: Manga, categories: [MangaCategory]) -> Bool {
        let setting = LibrarySettings.shared.defaultCategory
        if setting == "ask" { return !categories.isEmpty }
        if !setting.isEmpty, categories.contains(where: { $0.id == setting }) { manga.categoryIds = [setting] }
        return false
    }

    /// Adiciona direto do catálogo (toque longo). A atualização seguinte traz os capítulos, ou só o
    /// total quando a fonte o informa (a lista completa vem ao abrir a obra).
    static func add(_ work: UnifiedWork, context: ModelContext, categories: [MangaCategory]) {
        // A referência do id da obra: é onde estão o progresso, o histórico e os downloads.
        guard let ref = work.identityRef else { return }
        let manga: Manga
        let id = ref.id
        var descriptor = FetchDescriptor<Manga>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        let existing = try? context.fetch(descriptor).first
        let wasFavorite = existing?.isFavorite == true
        if let existing {
            manga = existing
            existing.isFavorite = true
            existing.favoriteAt = Date()
        } else {
            manga = Manga(sourceId: ref.sourceId, remoteUrl: ref.remoteUrl, title: work.title, genres: work.genres, coverUrl: work.coverUrl, isFavorite: true)
            context.insert(manga)
        }
        manga.sourcesJSON = work.refsJSON
        // "Perguntar" não cabe num toque longo: fica sem categoria.
        _ = applyDefaultCategory(to: manga, categories: categories)
        #if NEXUS_INTEGRATION
        if (try? context.save()) != nil, !wasFavorite {
            NexusConnection.shared.favorite(true, works: [.init(manga)])
        }
        #else
        try? context.save()
        #endif
        // Momento natural para pedir o aviso de capítulos novos: a pessoa acabou de acompanhar
        // uma obra. Antes a permissão só era pedida ao tocar em "Atualizar".
        if UpdateSettings.shared.notify {
            Task { _ = await UpdateNotifier.ensurePermission() }
        }
        let mangaId = manga.id
        Task { @MainActor in
            await LibraryUpdater.shared.update(categoryId: nil, context: context, mangaIds: [mangaId])
        }
    }
}
