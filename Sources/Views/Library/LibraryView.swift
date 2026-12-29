import SwiftUI
import SwiftData

public struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query(filter: #Predicate<Manga> { $0.isFavorite == true }, sort: \.title)
    private var favoriteMangas: [Manga]
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]
    /// Capítulos com algum estado (lido, marcado, começado): base dos filtros.
    @Query(filter: #Predicate<Chapter> { $0.isRead || $0.isBookmarked || $0.lastPageRead > 0 })
    private var activeChapters: [Chapter]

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
    @State private var isPreparingReader = false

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
            activeChapters: activeChapters
        )
    }

    private var selectedMangas: [Manga] {
        favoriteMangas.filter { selection.contains($0.id) }
    }

    private func openReader(for manga: Manga) {
        guard !isPreparingReader else { return }
        isPreparingReader = true
        let operation = OperationalDiagnostics.shared.begin("open_reader_to_first_page", screen: "library")
        Task {
            defer { isPreparingReader = false }
            let target = await model.loadReadingTarget(for: manga, context: modelContext)
            if target == nil { OperationalDiagnostics.shared.end(operation, .unavailable) }
            else { readerOpening = operation }
            readingTarget = target
        }
    }

    // MARK: - Corpo

    public var body: some View {
        NavigationStack(path: $path) {
            content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
            .floatingHeader { header }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSelecting { selectionBar }
            }
            .navigationTitle(selectionTitle)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UnifiedWork.self) { work in
                MangaDetailView(work: work)
            }
            .toolbar { toolbar }
            .tabBarVisibility(isSelecting ? .hidden : .automatic)
            .sheet(isPresented: $showSettings) {
                LibrarySettingsSheet(settings: model.settings, tags: GenreTags.counts(favoriteMangas.map(\.genres)))
            }
            .sheet(isPresented: Binding(get: { !categoryTargets.isEmpty }, set: { if !$0 { categoryTargets = [] } })) {
                CategoryPickerSheet(mangas: categoryTargets)
            }
            .confirmationDialog(removalTitle, isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remover", role: .destructive) {
                    OperationalDiagnostics.shared.activate("library_confirm_remove")
                    removeSelected()
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                if DownloadSettings.shared.deleteOnRemoveFromLibrary {
                    Text("Os downloads dessas obras também serão apagados.")
                }
            }
            .alert(
                "Capítulos não carregados",
                isPresented: Binding(get: { !model.missingListTitles.isEmpty }, set: { if !$0 { model.missingListTitles = [] } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Não foi possível baixar a lista de capítulos de \(model.missingListTitles.formatted(.list(type: .and))). Verifique a conexão e tente de novo.")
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

    private var selectionTitle: LocalizedStringKey {
        guard isSelecting else { return "" }
        switch selectedMangas.count {
        case 0: return "Selecione obras"
        case 1: return "1 obra selecionada"
        case let count: return "\(count) obras selecionadas"
        }
    }

    private var removalTitle: LocalizedStringKey {
        let count = selectedMangas.count
        return count == 1 ? "Remover 1 obra da biblioteca?" : "Remover \(count) obras da biblioteca?"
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
                            model.settings.hasActiveFilter || DownloadSettings.shared.downloadedOnly ? "Nada com esses filtros" : "Categoria vazia",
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
        .accessibilityAddTraits(selection.contains(manga.id) ? .isSelected : [])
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
                let visibleIDs = Set(visibleMangas.map(\.id))
                Menu {
                    Button("Selecionar obras visíveis", systemImage: "checkmark.circle") {
                        OperationalDiagnostics.shared.activate("library_select_all")
                        withAnimation(.snappy) {
                            selection.formUnion(visibleIDs)
                        }
                    }
                    .disabled(visibleIDs.isSubset(of: selection))
                    Button("Limpar seleção", systemImage: "xmark.circle") {
                        OperationalDiagnostics.shared.activate("library_clear_selection")
                        withAnimation(.snappy) {
                            selection.removeAll()
                        }
                    }
                    .disabled(selectedMangas.isEmpty)
                } label: {
                    Label("Opções de seleção", systemImage: "checklist")
                }
            }
        } else {
            PrimaryNavigationTitle(title: "Biblioteca")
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
                    .disabled(favoriteMangas.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private var selectionBar: some View {
        VStack(spacing: 0) {
            Divider()
            if dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 0) {
                    readingAction
                    categoryAction
                }
                HStack(spacing: 0) {
                    downloadAction
                    removeAction
                }
            } else {
                HStack(spacing: 0) {
                    readingAction
                    categoryAction
                    downloadAction
                    removeAction
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
        .tint(Theme.accent)
        .disabled(selectedMangas.isEmpty)
        .opacity(selectedMangas.isEmpty ? 0.5 : 1)
        .background {
            Theme.surface.ignoresSafeArea(edges: .bottom)
        }
    }

    private var readingAction: some View {
        Menu {
            Button("Marcar capítulos como lidos", systemImage: "checkmark.circle") {
                OperationalDiagnostics.shared.activate("library_mark_read")
                markSelected(read: true)
            }
            .diagnosticControl("library_mark_read")
            Button("Marcar capítulos como não lidos", systemImage: "circle") {
                OperationalDiagnostics.shared.activate("library_mark_unread")
                markSelected(read: false)
            }
            .diagnosticControl("library_mark_unread")
        } label: {
            selectionActionLabel("Leitura", systemImage: "checkmark.circle")
        }
        .accessibilityHint("Altera o estado de leitura dos capítulos salvos das obras selecionadas.")
    }

    private var categoryAction: some View {
        Button {
            OperationalDiagnostics.shared.activate("library_assign_category")
            categoryTargets = selectedMangas
        } label: {
            selectionActionLabel("Categorias", systemImage: "folder")
        }
        .diagnosticControl("library_assign_category")
        .accessibilityHint("Escolhe quais categorias cada obra selecionada terá ao salvar.")
    }

    private var downloadAction: some View {
        Button {
            OperationalDiagnostics.shared.activate("library_download")
            downloadSelected()
        } label: {
            selectionActionLabel("Baixar não lidos", systemImage: "arrow.down.circle")
        }
        .diagnosticControl("library_download")
        .accessibilityHint("Coloca na fila os capítulos não lidos das obras selecionadas.")
    }

    private var removeAction: some View {
        Button(role: .destructive) {
            OperationalDiagnostics.shared.activate("library_prompt_remove")
            confirmRemove = true
        } label: {
            selectionActionLabel("Remover", systemImage: "trash")
                .foregroundStyle(Theme.critical)
        }
        .diagnosticControl("library_prompt_remove")
        .accessibilityHint("Pede confirmação antes de remover as obras da biblioteca.")
    }

    private func selectionActionLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        VStack(spacing: Theme.Space.xs) {
            Image(systemName: systemImage)
                .font(.title3)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .padding(.vertical, Theme.Space.xs)
        .contentShape(Rectangle())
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
        let mangas = selectedMangas
        Task { await model.markRead(read, mangas: mangas, context: modelContext) }
        endSelection()
    }

    private func removeSelected() {
        model.remove(selectedMangas, context: modelContext)
        endSelection()
    }

    private func downloadSelected() {
        let mangas = selectedMangas
        Task { await model.downloadUnread(in: mangas, context: modelContext) }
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
