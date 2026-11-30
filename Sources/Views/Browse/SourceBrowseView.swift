import SwiftUI
import SwiftData

/// Populares, Recentes e Busca de uma só fonte, usando a `MangaSource` direto.
struct SourceBrowseView: View {
    @AppStorage(Preferences.Key.languageFilter) private var filterRaw: String = Preferences.Default.languageFilter.rawValue
    @Query(filter: #Predicate<Manga> { $0.isFavorite == true }) private var favorites: [Manga]
    @State private var model: SourceBrowseViewModel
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
                Picker("Ordem", selection: $model.mode) {
                    ForEach(CatalogSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(model.works) { work in
                    CatalogCell(work: work, filter: filter, index: index, showsLatestChapter: model.mode == .latest && model.activeQuery == nil)
                        .onAppear { if work.id == model.works.last?.id { model.loadMore() } }
                }
            }
            .padding()
            footer
        }
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $model.searchText, prompt: "Buscar em \(source.name)")
        .onSubmit(of: .search) { model.submitSearch() }
        .onChange(of: model.searchText) { _, _ in model.searchTextChanged() }
        .onChange(of: model.mode) { _, _ in model.reset() }
        .refreshable { model.reset() }
        .toolbar {
            if !source.baseUrl.isEmpty, URL(string: source.baseUrl) != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Abrir no navegador", systemImage: "safari") { showWeb = true }
                }
            }
        }
        .sheet(isPresented: $showWeb) {
            if let url = URL(string: source.baseUrl) {
                SourceWebView(title: source.name, url: url) { if model.error != nil { model.reset() } }
            }
        }
        .task { model.appear() }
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
                    Button("Resolver no navegador") { showWeb = true }
                        .buttonStyle(.borderedProminent)
                }
                Button("Tentar novamente") { model.reset() }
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
