import SwiftUI
import SwiftData

public struct HistoryView: View {
    @Query(sort: \HistoryEntry.readAt, order: .reverse)
    private var historyEntries: [HistoryEntry]
    @Query(filter: #Predicate<Manga> { $0.isFavorite == true })
    private var libraryMangas: [Manga]

    @Environment(\.modelContext) private var modelContext

    @State private var readerOpening: OperationalDiagnostics.Operation?
    @State private var resumingEntry: HistoryEntry?
    @State private var detailWork: UnifiedWork?
    @State private var confirmClear = false

    public init() {}

    public var body: some View {
        NavigationStack {
            Group {
                if historyEntries.isEmpty {
                    ContentUnavailableView("Nada lido ainda", systemImage: "clock")
                } else {
                    List {
                        ForEach(historyEntries) { entry in
                            HStack(spacing: Theme.Space.m) {
                                AsyncMangaCover(urlString: entry.coverUrl, cornerRadius: Theme.Radius.thumb)
                                    .frame(width: 44, height: 66)
                                    .onTapGesture {
                                        OperationalDiagnostics.shared.activate("history_work_cover")
                                        openWork(entry)
                                    }
                                    .diagnosticControl("history_work_cover")

                                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                    Text(entry.mangaTitle)
                                        .textRole(.bodyStrong)
                                        .lineLimit(1)
                                    Text(entry.chapterName)
                                        .textRole(.meta)
                                        .lineLimit(1)
                                    HStack(spacing: Theme.Space.s) {
                                        // Onde parou vira uma barra, não texto
                                        if entry.totalPages > 0 {
                                            PageProgress(page: entry.pageNumber, total: entry.totalPages)
                                        }
                                        Text(entry.readAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                                            .textRole(.caption)
                                            .lineLimit(1)
                                            .fixedSize()
                                    }
                                }
                            }
                            .padding(.vertical, Theme.Space.xs)
                            .contentShape(Rectangle())
                            .onTapGesture { resume(entry, control: "history_resume") }
                            .diagnosticControl("history_resume")
                            .contextMenu {
                                Button {
                                    resume(entry, control: "history_menu_resume")
                                } label: {
                                    Label("Continuar leitura", systemImage: "book")
                                }
                                Button {
                                    OperationalDiagnostics.shared.activate("history_menu_work")
                                    openWork(entry)
                                } label: {
                                    Label("Ver obra", systemImage: "info.circle")
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint("Continua a leitura")
                            .accessibilityAction(named: "Ver obra") { openWork(entry) }
                            .listRowBackground(Color.clear)
                            .listRowSeparatorTint(Theme.hairline)
                            .listRowInsets(EdgeInsets(top: Theme.Space.xs, leading: Theme.Space.margin, bottom: Theme.Space.xs, trailing: Theme.Space.margin))
                        }
                        .onDelete(perform: deleteEntries)
                        .listSectionSeparator(.hidden)
                    }
                    .listStyle(.plain)
                }
            }
            .themedList()
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $detailWork) { work in
                MangaDetailView(work: work)
            }
            .fullScreenCover(item: $resumingEntry) { entry in
                HistoryReaderLauncher(entry: entry, opening: readerOpening, onOpenWork: { openWork(entry) })
            }
            .toolbar {
                PrimaryNavigationTitle(title: "Histórico")
                if !historyEntries.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            OperationalDiagnostics.shared.activate("history_prompt_clear")
                            confirmClear = true
                        } label: { Image(systemName: "trash") }
                        .diagnosticControl("history_prompt_clear")
                            .accessibilityLabel("Limpar histórico")
                    }
                }
            }
            .confirmationDialog("Limpar todo o histórico?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Limpar", role: .destructive) {
                    OperationalDiagnostics.shared.activate("history_clear")
                    HistoryViewModel.delete(historyEntries, context: modelContext)
                }
            }
            .diagnosticScreen("history")
        }
    }

    private func resume(_ entry: HistoryEntry, control: StaticString) {
        OperationalDiagnostics.shared.activate(control)
        readerOpening = OperationalDiagnostics.shared.begin("open_reader_to_first_page", screen: "history")
        resumingEntry = entry
    }

    private func openWork(_ entry: HistoryEntry) {
        detailWork = HistoryViewModel.work(for: entry, favorites: libraryMangas)
    }

    private func deleteEntries(at offsets: IndexSet) {
        HistoryViewModel.delete(offsets.map { historyEntries[$0] }, context: modelContext)
    }
}

/// Página onde a leitura parou, como uma barra curta.
private struct PageProgress: View {
    let page: Int
    let total: Int

    var body: some View {
        Capsule()
            .fill(Theme.fill)
            .frame(width: 44, height: 3)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: 44 * min(max(Double(page) / Double(total), 0.04), 1))
            }
            .accessibilityLabel("Página \(page) de \(total)")
    }
}

/// Reabre o leitor no capítulo do histórico, na página onde parou.
private struct HistoryReaderLauncher: View {
    let entry: HistoryEntry
    let opening: OperationalDiagnostics.Operation?
    let onOpenWork: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var model = HistoryViewModel()

    var body: some View {
        if let resumed = model.resumed {
            ReaderView(
                mangaId: entry.mangaId,
                mangaTitle: entry.mangaTitle,
                chapters: resumed.chapters,
                initialChapterIndex: resumed.index,
                coverUrl: entry.coverUrl
            )
            .environment(\.diagnosticReaderOpening, opening)
        } else {
            ZStack {
                Color.black.ignoresSafeArea()
                if let errorMessage = model.errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(Theme.caution)
                        Text(errorMessage)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        HStack {
                            Button("Fechar") {
                                OperationalDiagnostics.shared.activate("history_reader_close")
                                dismiss()
                            }
                            .diagnosticControl("history_reader_close")
                                .buttonStyle(.bordered)
                            Button("Ver obra") {
                                OperationalDiagnostics.shared.activate("history_reader_open_work")
                                dismiss()
                                onOpenWork()
                            }
                            .diagnosticControl("history_reader_open_work")
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    VStack(spacing: 16) {
                        ProgressView()
                            .tint(.white)
                        Text(entry.chapterName)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
            // Fundo sempre preto: cores e botões no tom escuro
            .environment(\.colorScheme, .dark)
            .task {
                await model.resume(entry, context: modelContext)
                if model.resumed == nil {
                    OperationalDiagnostics.shared.end(opening, Task.isCancelled ? .abandoned : .unavailable)
                }
            }
            .diagnosticScreen("history_reader_loading")
        }
    }
}
