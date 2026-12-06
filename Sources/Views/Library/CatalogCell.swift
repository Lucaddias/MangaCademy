import SwiftUI
import SwiftData

/// Célula do catálogo: escurece obras da biblioteca e adiciona/remove com toque longo.
struct CatalogCell: View {
    let work: UnifiedWork
    let filter: LanguageFilter
    let index: LibraryIndex
    /// Mostra o último capítulo e quando saiu (em "Recentes").
    var showsLatestChapter = false
    var onOpen: (() -> Void)? = nil

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]

    var body: some View {
        let manga = index.manga(for: work)
        NavigationLink {
            MangaDetailView(work: work)
                .modifier(DiagnosticLinkArrival(action: onOpen))
        } label: {
            MangaGridItem(work: work, filter: filter)
                .markedInLibrary(manga != nil)
                .caption(showsLatestChapter ? work.latestChapterCaption() : nil)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let manga {
                Button("Remover da biblioteca", systemImage: "heart.slash", role: .destructive) {
                    OperationalDiagnostics.shared.activate("catalog_remove_from_library")
                    LibraryActions.removeFromLibrary(manga, context: modelContext)
                }
            } else {
                Button("Adicionar à biblioteca", systemImage: "heart") {
                    OperationalDiagnostics.shared.activate("catalog_add_to_library")
                    LibraryActions.add(work, context: modelContext, categories: categories)
                }
            }
        }
    }
}
