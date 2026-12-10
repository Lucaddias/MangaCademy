import SwiftUI
import SwiftData

/// Populares, Recentes e Busca de uma só fonte, usando a `MangaSource` direto.
struct SourceBrowseView: View {
    @Environment(\.modelContext) private var modelContext
    @AppStorage(Preferences.Key.languageFilter) private var filterRaw: String = Preferences.Default.languageFilter.rawValue
    @Query(filter: #Predicate<Manga> { $0.isFavorite == true }) private var favorites: [Manga]
    @State private var model: SourceBrowseViewModel
    @State private var diagnosticSearch = DiagnosticSearch()
    @State private var showWeb = false

    init(source: MangaSource) {
        _model = State(initialValue: SourceBrowseViewModel(source: source))
    }

    private let columns = [GridItem(.adaptive(minimum: 105, maximum: 130), spacing: 14)]
    private var filter: LanguageFilter { LanguageFilter(rawValue: filterRaw) ?? .portuguese }
    var body: some View {
        @Bindable var model = model
        let source = model.source
        let index = LibraryIndex(favorites)
        ScrollView {
            if model.activeQuery == nil {
                Picker("Ordem", selection: diagnosticBinding($model.mode, "source_browse_mode")) {
                    ForEach(CatalogSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .diagnosticControl("source_browse_mode")
                .pickerStyle(.segmented)
                .padding(.horizontal)
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(model.works) { work in
                    CatalogCell(work: work, filter: filter, index: index, showsLatestChapter: model.mode == .latest && model.activeQuery == nil,
                                onOpen: diagnosticSearch.openedWork)
                        .onAppear { if work.id == model.works.last?.id { model.loadMore() } }
                }
            }
            .padding()
            footer
        }
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .searchable(text: $model.searchText, prompt: "Buscar em \(source.name)")
        .onSubmit(of: .search) {
            OperationalDiagnostics.shared.activate("source_submit_search")
            diagnosticSearch.start(screen: "source_catalog", search: !model.searchText.trimmed.isEmpty)
            model.submitSearch()
        }
        .onChange(of: model.searchText) { _, _ in
            if model.searchText.trimmed.isEmpty && model.activeQuery != nil {
                diagnosticSearch.start(screen: "source_catalog", search: false)
            }
            model.searchTextChanged()
        }
        .onChange(of: model.mode) { _, _ in reload() }
        .refreshable { HTTPClient.$cacheMode.withValue(.revalidate) { reload() } }
        .onAppear { diagnosticSearch.reappear() }
        .onDisappear { diagnosticSearch.leave() }
        .onChange(of: diagnosticLoadResult, initial: true) { _, result in diagnosticSearch.loaded(result) }
        .toolbar {
            if !source.baseUrl.isEmpty, URL(string: source.baseUrl) != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Abrir no navegador", systemImage: "safari") {
                        OperationalDiagnostics.shared.activate("source_open_web")
                        showWeb = true
                    }
                    .diagnosticControl("source_open_web")
                }
            }
        }
        .sheet(isPresented: $showWeb) {
            if let url = URL(string: source.baseUrl) {
                SourceWebView(title: source.name, url: url) {
                    SourceRouter.shared.resetHealth(for: source.id)
                    if model.error != nil { reload() }
                }
            }
        }
        .task {
            let context = modelContext
            model.onLatestPage = { items in LibraryUpdater.shared.observeRecent(items, context: context) }
            if model.works.isEmpty { diagnosticSearch.start(screen: "source_catalog", search: model.activeQuery != nil) }
            model.appear()
        }
        .diagnosticScreen("source_catalog")
    }

    private func reload() {
        diagnosticSearch.start(screen: "source_catalog", search: model.activeQuery != nil)
        model.reset()
    }

    private var diagnosticLoadResult: DiagnosticEvent.Result? {
        if !model.works.isEmpty { return .success }
        if let error = model.error { return .classify(error) }
        return !model.hasNext ? .empty : nil
    }

    @ViewBuilder
    private var footer: some View {
        if let error = model.error, model.works.isEmpty || !model.hasNext {
            VStack(spacing: 10) {
                Image(systemName: model.isBlocked ? "shield.lefthalf.filled" : "wifi.exclamationmark")
                    .font(.largeTitle)
                    .foregroundStyle(Theme.inkSecondary)
                Text(error.localizedDescription)
                    .font(.subheadline)
                    .foregroundStyle(Theme.inkSecondary)
                    .multilineTextAlignment(.center)
                if model.isBlocked {
                    Button("Resolver no navegador") {
                        OperationalDiagnostics.shared.activate("source_resolve_block")
                        showWeb = true
                    }
                    .diagnosticControl("source_resolve_block")
                        .buttonStyle(.borderedProminent)
                }
                Button("Tentar novamente") {
                    OperationalDiagnostics.shared.activate("source_retry")
                    SourceRouter.shared.resetHealth(for: model.source.id)
                    reload()
                }
                .diagnosticControl("source_retry")
            }
            .padding()
        } else if model.isLoading {
            ProgressView().padding()
        } else if model.works.isEmpty {
            Text(model.activeQuery == nil ? "Nenhuma obra" : "Nada encontrado para “\(model.activeQuery ?? "")”")
                .foregroundStyle(Theme.inkSecondary)
                .padding()
        }
    }
}
