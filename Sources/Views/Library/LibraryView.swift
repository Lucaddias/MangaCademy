import SwiftUI
import SwiftData

public struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(filter: #Predicate<Manga> { $0.isFavorite == true }, sort: \.title)
    private var favoriteMangas: [Manga]
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]
    /// Capítulos com algum estado (lido, marcado, começado): base dos filtros.
    @Query(filter: #Predicate<Chapter> { $0.isRead || $0.isBookmarked || $0.lastPageRead > 0 })
    private var activeChapters: [Chapter]
    @Query private var trackRecords: [TrackRecord]

    @AppStorage(Preferences.Key.languageFilter) private var filterRaw: String = Preferences.Default.languageFilter.rawValue
    @State private var model = LibraryViewModel()
    @State private var updater = LibraryUpdater.shared
    @State private var path: [UnifiedWork] = []

    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    @State private var showSettings = false
    @State private var categoryTargets: [Manga] = []
    @State private var confirmRemove = false
    @State private var readerOpening: OperationalDiagnostics.Operation?
    @State private var readingTarget: LibraryReadingTarget?

    private var filter: LanguageFilter { LanguageFilter(rawValue: filterRaw) ?? .portuguese }

    public init() {}

    // MARK: - Dados

    private var tabs: [(id: String, name: String)] {
        model.tabs(categories: categories, favorites: favoriteMangas)
    }

    private var activeTab: String {
        model.activeTab(categories: categories, favorites: favoriteMangas)
    }

    private var visibleMangas: [Manga] {
        model.visibleMangas(
            in: activeTab,
            favorites: favoriteMangas,
            categories: categories,
            activeChapters: activeChapters,
            trackRecords: trackRecords
        )
    }

    private var selectedMangas: [Manga] {
        favoriteMangas.filter { selection.contains($0.id) }
    }

    private var hasSelectedWorks: Bool {
        isSelecting && !selectedMangas.isEmpty
    }

    private func openReader(for manga: Manga) {
        let operation = OperationalDiagnostics.shared.begin("open_reader_to_first_page", screen: "library")
        readingTarget = model.readingTarget(for: manga, context: modelContext)
        if readingTarget == nil { OperationalDiagnostics.shared.end(operation, .unavailable) }
        else { readerOpening = operation }
    }

    // MARK: - Corpo

    public var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
            .floatingHeader { header }
            .navigationTitle(isSelecting ? "\(selectedMangas.count) selecionadas" : "Biblioteca")
            .navigationDestination(for: UnifiedWork.self) { work in
                MangaDetailView(work: work)
            }
            .searchable(text: $model.searchText, prompt: "Título, autor:, genero:, src:")
            .toolbar { toolbar }
            .tabBarVisibility(hasSelectedWorks ? .hidden : .automatic)
            .sheet(isPresented: $showSettings) {
                LibrarySettingsSheet(settings: model.settings, tags: GenreTags.counts(favoriteMangas.map(\.genres)))
            }
            .sheet(isPresented: Binding(get: { !categoryTargets.isEmpty }, set: { if !$0 { categoryTargets = [] } })) {
                CategoryPickerSheet(mangas: categoryTargets)
            }
            .confirmationDialog("Remover \(selectedMangas.count) obras da biblioteca?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remover", role: .destructive) {
                    OperationalDiagnostics.shared.activate("library_confirm_remove")
                    removeSelected()
                }
            }
            .fullScreenCover(item: $readingTarget) { target in
                ReaderView(mangaId: target.mangaId, mangaTitle: target.title, chapters: target.chapters, initialChapterIndex: target.index, coverUrl: target.coverUrl)
                    .environment(\.diagnosticReaderOpening, readerOpening)
            }
            .task(id: favoriteMangas.count) { model.refreshDownloadCounts(favorites: favoriteMangas) }
            .onChange(of: AppNavigation.shared.pendingMangaId, initial: true) { _, id in
                guard let id, let manga = favoriteMangas.first(where: { $0.id == id }) else { return }
                AppNavigation.shared.pendingMangaId = nil
                endSelection()
                path = [UnifiedWork(libraryManga: manga)]
            }
            .onReceive(NotificationCenter.default.publisher(for: .downloadsChanged)) { _ in model.refreshDownloadCounts(favorites: favoriteMangas) }
            .diagnosticScreen("library")
        }
    }

    /// Categorias e progresso da atualização, por cima da grade (translúcido, não empurra o conteúdo).
    @ViewBuilder
    private var header: some View {
        let showsTabs = model.settings.showCategoryTabs && tabs.count > 1 && !favoriteMangas.isEmpty
        if showsTabs || updater.isRunning {
            VStack(spacing: Theme.Space.s) {
                if showsTabs { categoryBar }
                if updater.isRunning { UpdateProgressBar(updater: updater) }
            }
            .padding(.vertical, Theme.Space.s)
        }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.s) {
                ForEach(tabs, id: \.id) { tab in
                    let selected = tab.id == activeTab
                    Button {
                        OperationalDiagnostics.shared.activate("library_choose_category")
                        withAnimation(.snappy) { model.settings.selectedCategory = tab.id }
                    } label: {
                        Chip(title: tab.name, count: model.mangas(in: tab.id, categories: categories, favorites: favoriteMangas).count, isSelected: selected)
                    }
                    .diagnosticControl("library_choose_category")
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, Theme.Space.margin)
        }
    }

    @ViewBuilder
    private var content: some View {
        if favoriteMangas.isEmpty {
            ContentUnavailableView {
                Label("Biblioteca vazia", systemImage: "books.vertical")
            } description: {
                Text("Adicione obras pelo Explorar.")
            } actions: {
                Button("Explorar") {
                    OperationalDiagnostics.shared.activate("library_go_to_browse")
                    AppNavigation.shared.tab = .browse
                }
                .diagnosticControl("library_go_to_browse")
                    .buttonStyle(.borderedProminent)
            }
        } else {
            let list = visibleMangas
            GeometryReader { proxy in
                ScrollView {
                    if list.isEmpty {
                        ContentUnavailableView(
                            model.settings.hasActiveFilter || !model.searchText.isEmpty ? "Nada com esses filtros" : "Categoria vazia",
                            systemImage: "line.3.horizontal.decrease.circle"
                        )
                        .padding(.top, 60)
                    } else if model.settings.displayMode == .list {
                        LazyVStack(spacing: 0) {
                            ForEach(list) { manga in
                                cell(manga)
                                    .padding(.horizontal, Theme.Space.margin)
                                Rectangle()
                                    .fill(Theme.hairline)
                                    .frame(height: 0.5)
                                    .padding(.leading, Theme.Space.margin + 46 + Theme.Space.m)
                            }
                        }
                    } else {
                        LazyVGrid(columns: columns(width: proxy.size.width, landscape: proxy.size.width > proxy.size.height), spacing: Theme.Space.gridRow) {
                            ForEach(list) { manga in
                                cell(manga)
                            }
                        }
                        .padding(.horizontal, Theme.Space.margin)
                        .padding(.vertical, Theme.Space.s)
                    }
                }
                .refreshable {
                    // Puxar para atualizar atualiza a aba aberta.
                    await updater.update(categoryId: model.settings.showCategoryTabs && !categories.isEmpty ? activeTab : nil, context: modelContext)
                }
            }
        }
    }

    private func columns(width: CGFloat, landscape: Bool) -> [GridItem] {
        let count = landscape ? model.settings.landscapeColumns : model.settings.portraitColumns
        if count > 0 {
            return Array(repeating: GridItem(.flexible(), spacing: Theme.Space.gutter), count: count)
        }
        let minimum: CGFloat = model.settings.displayMode == .coverOnly ? 90 : 105
        return [GridItem(.adaptive(minimum: minimum, maximum: 130), spacing: Theme.Space.gutter)]
    }

    private func cell(_ manga: Manga) -> some View {
        let work = UnifiedWork(libraryManga: manga)
        let item = MangaGridItem(
            work: work,
            filter: filter,
            unreadCount: model.settings.showUnreadBadge && manga.unreadCount > 0 ? manga.unreadCount : nil
        )
        .library(
            mode: model.settings.displayMode,
            downloadCount: model.settings.showDownloadBadge ? model.downloadCount(for: manga) : nil,
            isSelected: selection.contains(manga.id),
            onContinue: model.settings.showContinueButton && manga.unreadCount > 0 && !isSelecting ? { openReader(for: manga) } : nil
        )
        return Button {
            OperationalDiagnostics.shared.activate("library_work_row")
            if isSelecting {
                toggleSelection(manga.id)
            } else {
                path.append(work)
            }
        } label: {
            if model.settings.showLanguageBadge { item } else { item.withoutLanguages() }
        }.diagnosticControl("library_work_row")
        .buttonStyle(.plain)
        .highPriorityGesture(LongPressGesture().onEnded { _ in
            if !isSelecting {
                withAnimation(.snappy) {
                    isSelecting = true
                    selection = [manga.id]
                }
            }
        })
    }

    // MARK: - Barra

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button("Cancelar") {
                    OperationalDiagnostics.shared.activate("library_cancel_selection")
                    endSelection()
                }
                .diagnosticControl("library_cancel_selection")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Selecionar tudo") {
                        OperationalDiagnostics.shared.activate("library_select_all")
                        withAnimation(.snappy) {
                            selection = Set(visibleMangas.map(\.id))
                        }
                    }
                    Button("Inverter seleção") {
                        OperationalDiagnostics.shared.activate("library_invert_selection")
                        withAnimation(.snappy) {
                            selection = Set(visibleMangas.map(\.id)).subtracting(selection)
                        }
                    }
                } label: {
                    Image(systemName: "checklist")
                }
            }
            if hasSelectedWorks {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        OperationalDiagnostics.shared.activate("library_mark_read")
                        markSelected(read: true)
                    } label: { Image(systemName: "checkmark.circle") }
                    .diagnosticControl("library_mark_read")
                        .accessibilityLabel("Marcar como lidas")
                    Spacer()
                    Button {
                        OperationalDiagnostics.shared.activate("library_mark_unread")
                        markSelected(read: false)
                    } label: { Image(systemName: "circle") }
                    .diagnosticControl("library_mark_unread")
                        .accessibilityLabel("Marcar como não lidas")
                    Spacer()
                    Button {
                        OperationalDiagnostics.shared.activate("library_assign_category")
                        categoryTargets = selectedMangas
                    } label: { Image(systemName: "folder") }
                    .diagnosticControl("library_assign_category")
                        .accessibilityLabel("Mudar categoria")
                    Spacer()
                    Button {
                        OperationalDiagnostics.shared.activate("library_download")
                        downloadSelected()
                    } label: { Image(systemName: "arrow.down.circle") }
                    .diagnosticControl("library_download")
                        .accessibilityLabel("Baixar não lidos")
                    Spacer()
                    Button(role: .destructive) {
                        OperationalDiagnostics.shared.activate("library_prompt_remove")
                        confirmRemove = true
                    } label: { Image(systemName: "trash") }
                    .diagnosticControl("library_prompt_remove")
                        .accessibilityLabel("Remover da biblioteca")
                }
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    OperationalDiagnostics.shared.activate("library_random_work")
                    if let manga = visibleMangas.randomElement() { path.append(UnifiedWork(libraryManga: manga)) }
                } label: {
                    Image(systemName: "shuffle")
                }
                .diagnosticControl("library_random_work")
                .accessibilityLabel("Abrir obra aleatória")
                .disabled(favoriteMangas.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    OperationalDiagnostics.shared.activate("library_open_settings")
                    showSettings = true
                } label: {
                    Image(systemName: model.settings.hasActiveFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .diagnosticControl("library_open_settings")
                .accessibilityLabel("Filtrar, ordenar e exibição")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        OperationalDiagnostics.shared.activate("library_refresh")
                        Task { await updater.update(categoryId: nil, context: modelContext) }
                    } label: {
                        Label("Atualizar biblioteca", systemImage: "arrow.clockwise")
                    }
                    NavigationLink {
                        CategoryManagerView()
                    } label: {
                        Label("Categorias", systemImage: "folder")
                    }
                    Button {
                        OperationalDiagnostics.shared.activate("library_start_selection")
                        isSelecting = true
                    } label: {
                        Label("Selecionar", systemImage: "checkmark.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    // MARK: - Ações

    private func toggleSelection(_ id: String) {
        withAnimation(.snappy) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        }
    }

    private func endSelection() {
        withAnimation(.snappy) {
            isSelecting = false
            selection = []
        }
    }

    private func markSelected(read: Bool) {
        model.markRead(read, mangas: selectedMangas, context: modelContext)
        endSelection()
    }

    private func removeSelected() {
        model.remove(selectedMangas, context: modelContext)
        endSelection()
    }

    private func downloadSelected() {
        model.downloadUnread(in: selectedMangas, context: modelContext)
        endSelection()
    }
}

extension MangaGridItem {
    func withoutLanguages() -> MangaGridItem {
        MangaGridItem(
            title: title,
            coverUrl: coverUrl,
            coverReferer: coverReferer,
            coverFallbacks: coverFallbacks,
            badgeText: badgeText,
            languageText: nil,
            sourceCount: sourceCount,
            unreadCount: unreadCount
        )
        .library(mode: displayMode, downloadCount: downloadCount, isSelected: isSelected, onContinue: onContinue)
    }
}

/// Barra fina do progresso da atualização da biblioteca, com o contador ao lado.
struct UpdateProgressBar: View {
    let updater: LibraryUpdater

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            ProgressView(value: Double(updater.progress), total: Double(max(updater.total, 1)))
                .tint(Theme.accent)
            Text("\(updater.progress)/\(updater.total)")
                .textRole(.caption)
                .monospacedDigit()
            if updater.isRunning {
                Button {
                    OperationalDiagnostics.shared.activate("library_cancel_update")
                    updater.cancel()
                } label: {
                    Image(systemName: "stop.circle")
                }
                .diagnosticControl("library_cancel_update")
                .buttonStyle(.plain)
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityLabel("Parar atualização")
            }
        }
        .padding(.horizontal, Theme.Space.margin)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Atualizando \(updater.progress) de \(updater.total)")
    }
}
