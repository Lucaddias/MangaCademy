import SwiftUI
import SwiftData

/// Catálogo unificado de todas as fontes Keiyoushi com motor iOS, em todos os idiomas, ou de uma fonte só
/// (menu do título). O idioma preferido (Ajustes) só decide a ordem dos selos de idioma.
public struct BrowseView: View {
    @Environment(\.modelContext) private var modelContext
    @AppStorage(Preferences.Key.languageFilter) private var filterRaw: String = Preferences.Default.languageFilter.rawValue
    @AppStorage(Preferences.Key.showNsfwSources) private var showNsfw = Preferences.Default.showNsfwSources
    @AppStorage(Preferences.Key.blockAdultTags) private var blockAdult = Preferences.Default.blockAdultTags

    @AppStorage(Preferences.Key.catalogSource) private var sourceId = ""

    @Query(filter: #Predicate<Manga> { $0.isFavorite == true }) private var favorites: [Manga]
    @State private var model = BrowseViewModel()
    @State private var showSourcePicker = false
    @State private var showTagPicker = false
    @FocusState private var searchFocused: Bool

    private let columns = [
        GridItem(.adaptive(minimum: 105, maximum: 130), spacing: Theme.Space.gutter)
    ]

    /// Idioma preferido: vem primeiro nos selos de cada obra.
    private var preferred: LanguageFilter {
        LanguageFilter(rawValue: filterRaw) ?? .portuguese
    }

    public init() {}

    public var body: some View {
        NavigationStack {
            catalog
                // O cabeçalho próprio faz o papel da barra; o título fica para o botão de voltar
                .toolbar(.hidden, for: .navigationBar)
                .navigationTitle(title)
                .navigationDestination(for: UnifiedWork.self) { work in
                    MangaDetailView(work: work)
                }
        }
    }

    private var catalog: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
            // Título, busca e filtros numa faixa translúcida: as capas passam por baixo
            .floatingHeader { header }
            .sheet(isPresented: $showSourcePicker) {
                NavigationStack {
                    CatalogSourcePicker(selection: $sourceId)
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showTagPicker) {
                NavigationStack {
                    TagPickerList(tags: model.feed.availableTags, selection: tagSelection)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("OK") { showTagPicker = false }
                            }
                        }
                }
                .presentationDetents([.medium, .large])
            }
            .onChange(of: model.searchText) { _, _ in
                if model.clearSearchIfNeeded() { reload() }
            }
            .onChange(of: model.sort) { _, _ in reload() }
            .onChange(of: sourceId) { _, _ in reload() }
            .onChange(of: showNsfw) { _, _ in reload() }
            .onChange(of: blockAdult) { _, _ in reload() }
            .task {
                if model.feed.totalSources == 0 { reload() }
            }
            .onChange(of: model.sourceSettings.disabledSources) { _, _ in reload() }
            .onChange(of: model.sourceSettings.disabledLanguages) { _, _ in reload() }
    }

    // MARK: - Cabeçalho

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            sourceMenu
                .padding(.horizontal, Theme.Space.margin)
            searchField
                .padding(.horizontal, Theme.Space.margin)
            filterChips
        }
        .padding(.top, Theme.Space.xs)
        .padding(.bottom, Theme.Space.m)
    }

    /// "Explorar" = todas as fontes; o menu troca para uma fonte só.
    private var title: String {
        selectedSource?.name ?? "Explorar"
    }

    private var selectedSource: MangaSource? {
        model.selectedSource(id: sourceId, includeNsfw: showNsfw)
    }

    private var quickSources: [MangaSource] {
        model.quickSources(selected: selectedSource, featuredID: CatalogSourcePicker.featuredId, includeNsfw: showNsfw)
    }

    private var sourceMenu: some View {
        Menu {
            Picker("Fonte", selection: $sourceId) {
                Text("Todas as fontes").tag("")
                ForEach(quickSources, id: \.id) { source in
                    Text(source.name).tag(source.id)
                }
            }
            Button("Outras fontes…", systemImage: "list.bullet") { showSourcePicker = true }
        } label: {
            HStack(spacing: Theme.Space.xs) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.inkSecondary)
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Fonte: \(selectedSource?.name ?? "todas")")
        .accessibilityHint("Troca a fonte do catálogo")
    }

    private var searchField: some View {
        @Bindable var model = model
        return HStack(spacing: Theme.Space.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.inkTertiary)
            TextField("", text: $model.searchText, prompt: Text(searchPrompt).foregroundStyle(Theme.inkTertiary))
                .foregroundStyle(Theme.ink)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit {
                    model.submitSearch()
                    reload()
                }
            if !model.searchText.isEmpty {
                Button {
                    model.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.inkTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Limpar busca")
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .frame(height: 40)
        .floatingSurface(in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { searchFocused = true }
    }

    private var searchPrompt: String {
        selectedSource.map { "Buscar em \($0.name)" } ?? "Buscar em todas as fontes"
    }

    /// Ordem e tags. Na busca a ordem não vale e some; as tags ficam só na folha do botão.
    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.s) {
                if model.activeQuery == nil {
                    ForEach(CatalogSort.allCases) { option in
                        Button {
                            withAnimation(.snappy) { model.sort = option }
                        } label: {
                            Chip(title: option.rawValue, isSelected: model.sort == option, large: true)
                        }
                        .accessibilityAddTraits(model.sort == option ? .isSelected : [])
                    }
                }
                Button { showTagPicker = true } label: {
                    Chip(title: "Tags",
                         count: model.feed.tagFilter.isEmpty ? nil : model.feed.tagFilter.count,
                         systemImage: "tag",
                         isSelected: !model.feed.tagFilter.isEmpty,
                         large: true)
                }
                .accessibilityLabel(model.feed.tagFilter.isEmpty ? "Tags" : "Tags: \(tagNames)")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Theme.Space.margin)
        }
        .scrollClipDisabled()
    }

    private var tagSelection: Binding<Set<String>> {
        Binding(get: { model.feed.tagFilter }, set: { model.feed.setTagFilter($0) })
    }

    private var tagNames: String {
        model.feed.tagFilter.map(GenreTags.label(for:)).sorted().joined(separator: " + ")
    }

    // MARK: - Conteúdo

    @ViewBuilder
    private var content: some View {
        if model.feed.works.isEmpty {
            if model.feed.isExhausted {
                emptyState
            } else {
                VStack(spacing: Theme.Space.s) {
                    ProgressView()
                    Text(loadingTitle)
                        .textRole(.meta)
                        .multilineTextAlignment(.center)
                    if model.feed.totalSources > 1 {
                        Text("\(model.feed.finishedSources)/\(model.feed.totalSources) fontes")
                            .textRole(.caption)
                            .monospacedDigit()
                    }
                }
                .padding(Theme.Space.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: Theme.Space.gridRow) {
                    let index = LibraryIndex(favorites)
                    ForEach(model.feed.works) { work in
                        CatalogCell(work: work, filter: preferred, index: index, showsLatestChapter: model.feed.mode == .latest)
                            .onAppear { model.feed.onAppear(of: work) }
                    }
                }
                .padding(.horizontal, Theme.Space.margin)
                .padding(.vertical, Theme.Space.s)

                footer
                    .padding(.vertical, Theme.Space.xl)
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable { reload() }
        }
    }

    /// Uma linha de status no fim da grade: total ao terminar, progresso enquanto carrega.
    @ViewBuilder
    private var footer: some View {
        VStack(spacing: Theme.Space.s) {
            if model.feed.isExhausted {
                Text(summaryText)
                    .textRole(.caption)
                    .multilineTextAlignment(.center)
            } else {
                VStack(spacing: Theme.Space.s) {
                    ProgressView()
                    if model.feed.inFlight > 0 && model.feed.totalSources > 1 {
                        Text("\(model.feed.finishedSources)/\(model.feed.totalSources) fontes")
                            .textRole(.caption)
                            .monospacedDigit()
                    }
                }
                // Sentinela: se o fim da lista ficou visível, pede mais obras
                .onAppear { model.feed.requestMore() }
            }
            blockedNote
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Theme.Space.margin)
    }

    private var loadingTitle: String {
        if !model.feed.tagFilter.isEmpty { return "Procurando \(tagNames)" }
        if let activeQuery = model.activeQuery { return "Buscando “\(activeQuery)”" }
        return "Carregando catálogo"
    }

    private var summaryText: String {
        guard selectedSource == nil else { return "\(model.feed.works.count) obras" }
        var parts = ["\(model.feed.works.count) obras", "\(model.feed.respondingSources) fontes"]
        if model.feed.failedSources > 0 { parts.append("\(model.feed.failedSources) fora do ar") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var blockedNote: some View {
        if model.feed.blockedCount > 0 {
            Label("\(model.feed.blockedCount) ocultas", systemImage: "eye.slash")
                .textRole(.caption)
                .accessibilityLabel("\(model.feed.blockedCount) obras com tag adulta ocultas")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !model.feed.tagFilter.isEmpty {
            ContentUnavailableView {
                Label("Nenhuma obra com essas tags", systemImage: "tag.slash")
            } description: {
                Text(tagNames)
            } actions: {
                Button("Limpar tags") { model.feed.setTagFilter([]) }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            sourcesEmptyState
        }
    }

    private var sourcesEmptyState: some View {
        ContentUnavailableView {
            Label(model.activeQuery == nil ? selectedSource.map { "\($0.name) não respondeu" } ?? "Nenhuma fonte respondeu" : "Nada encontrado",
                  systemImage: model.activeQuery == nil ? "wifi.exclamationmark" : "magnifyingglass")
        } description: {
            if model.activeQuery == nil { Text("Verifique sua conexão.") }
        } actions: {
            Button("Tentar de novo") { reload() }
                .buttonStyle(.borderedProminent)
            blockedNote
        }
    }

    private func reload() {
        model.reload(sourceId: selectedSource?.id, includeNsfw: showNsfw, context: modelContext)
    }
}
