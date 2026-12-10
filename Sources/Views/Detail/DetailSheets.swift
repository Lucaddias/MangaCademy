import SwiftUI
import SwiftData
import PhotosUI

/// Filtros, ordem e exibição da lista de capítulos.
struct ChapterOptionsSheet: View {
    @Binding var flags: ChapterListFlags
    @State private var savedAsDefault = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Filtrar") {
                    triRow("Não lidos", \.unread)
                    triRow("Com marcador", \.bookmarked)
                    triRow("Baixados", \.downloaded)
                }
                Section("Ordenar") {
                    Picker("Ordem", selection: diagnosticBinding($flags.sort, "detail_sheets_sort")) {
                        ForEach(ChapterListFlags.Sort.allCases) { Text($0.title).tag($0) }
                    }
                    .diagnosticControl("detail_sheets_sort")
                    Toggle("Decrescente", isOn: diagnosticBinding($flags.descending, "detail_sheets_descending"))
                    .diagnosticControl("detail_sheets_descending")
                }
                Section("Exibição") {
                    Picker("Nome", selection: diagnosticBinding($flags.showNumber, "detail_sheets_show_number")) {
                        Text("Nome da fonte").tag(false)
                        Text("Número do capítulo").tag(true)
                    }
                    .diagnosticControl("detail_sheets_show_number")
                    Toggle("Esconder capítulos faltando", isOn: diagnosticBinding($flags.hideMissing, "detail_sheets_hide_missing"))
                    .diagnosticControl("detail_sheets_hide_missing")
                }
                Section {
                    Button(savedAsDefault ? "Definido como padrão ✓" : "Definir como padrão") {
                        OperationalDiagnostics.shared.activate("chapter_flags_save_default")
                        ChapterListFlags.globalDefault = flags
                        savedAsDefault = true
                    }
                    .diagnosticControl("chapter_flags_save_default")
                } footer: {
                    Text("Obras sem ajuste próprio usam o padrão.")
                }
            }
            .themedList()
            .navigationTitle("Capítulos")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .diagnosticScreen("chapter_options")
    }

    private func triRow(_ title: String, _ keyPath: WritableKeyPath<ChapterListFlags, TriState>) -> some View {
        Button {
            OperationalDiagnostics.shared.activate("chapter_flag_cycle")
            flags[keyPath: keyPath] = flags[keyPath: keyPath].next
        } label: {
            HStack {
                Image(systemName: flags[keyPath: keyPath].symbol)
                    .foregroundStyle(flags[keyPath: keyPath] == .exclude ? Theme.critical : Theme.accent)
                Text(title).foregroundStyle(Theme.ink)
            }
        }
        .diagnosticControl("chapter_flag_cycle")
    }
}

/// Esconder scans/fontes da obra e escolher a fonte preferida nos capítulos repetidos.
struct ScanlatorFilterSheet: View {
    let scanlators: [String]
    let sourceIds: [String]
    @Binding var excluded: Set<String>
    @Binding var preferredSourceId: String?
    let canSave: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Fonte preferida", selection: diagnosticBinding($preferredSourceId, "detail_sheets_preferred_source_id")) {
                        Text("Automática (a mais completa)").tag(String?.none)
                        ForEach(sourceIds, id: \.self) { id in
                            Text(SourceRouter.shared.sourceName(id: id)).tag(String?.some(id))
                        }
                    }
                    .diagnosticControl("detail_sheets_preferred_source_id")
                } footer: {
                    Text("Quando o mesmo capítulo existe em várias fontes, fica o da fonte preferida.")
                }
                if sourceIds.count > 1 {
                    Section("Fontes") {
                        ForEach(sourceIds, id: \.self) { id in
                            toggle(SourceRouter.shared.sourceName(id: id), key: ScanlatorFilter.sourceKey(id))
                        }
                    }
                }
                Section {
                    if scanlators.isEmpty {
                        Text("As fontes desta obra não informam as scans.")
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    ForEach(scanlators, id: \.self) { scan in
                        toggle(scan, key: scan)
                    }
                } header: {
                    Text("Scans")
                } footer: {
                    if !canSave { Text("Só fica salvo para obras da biblioteca.") }
                }
            }
            .themedList()
            .navigationTitle("Scans e fontes")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .diagnosticScreen("scanlator_filter")
    }

    private func toggle(_ title: String, key: String) -> some View {
        Toggle(title, isOn: diagnosticBinding(Binding(
            get: { !excluded.contains(key) },
            set: { show in
                if show { excluded.remove(key) } else { excluded.insert(key) }
            }
        ), "detail_sheets_scanlator_enabled"))
        .diagnosticControl("detail_sheets_scanlator_enabled")
    }
}

/// Fontes da obra unificada: separar uma unificação errada, anexar à mão e trocar a capa.
struct ManageSourcesSheet: View {
    let model: WorkDetailViewModel
    let onChange: () -> Void
    let onCoverChange: (WorkSourceRef) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.work.refs) { ref in
                        HStack(spacing: 12) {
                            AsyncMangaCover(urlString: ref.coverUrl, cornerRadius: 4, referer: SourceRouter.shared.getSource(id: ref.sourceId)?.imageReferer)
                                .frame(width: 36, height: 54)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ref.sourceName).font(.subheadline.bold())
                                Text(ref.title).font(.caption).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                            }
                            Spacer()
                            if ref.coverUrl != nil && ref.coverUrl == model.work.coverUrl {
                                Image(systemName: "photo.fill").foregroundStyle(Theme.inkSecondary)
                            }
                        }
                        .swipeActions {
                            if model.work.refs.count > 1 {
                                Button("Separar", role: .destructive) {
                                    OperationalDiagnostics.shared.activate("sources_confirm_detach")
                                    Task {
                                        await model.detach(refId: ref.id)
                                        onChange()
                                    }
                                }
                            }
                        }
                        .contextMenu {
                            if ref.coverUrl != nil {
                                Button {
                                    OperationalDiagnostics.shared.activate("sources_use_cover")
                                    onCoverChange(ref)
                                } label: { Label("Usar esta capa", systemImage: "photo") }
                            }
                            if model.work.refs.count > 1 {
                                Button(role: .destructive) {
                                    OperationalDiagnostics.shared.activate("sources_detach")
                                    Task {
                                        await model.detach(refId: ref.id)
                                        onChange()
                                    }
                                } label: {
                                    Label("Separar desta obra", systemImage: "scissors")
                                }
                            }
                        }
                    }
                } footer: {
                    Text("Deslize para separar uma fonte unificada por engano. Toque e segure para usar a capa dela.")
                }
                Section {
                    NavigationLink {
                        AttachSourceView(title: model.displayTitle) { ref in
                            Task {
                                await model.attach(ref)
                                onChange()
                            }
                            dismiss()
                        }
                    } label: {
                        Label("Adicionar fonte manualmente", systemImage: "plus")
                    }
                }
            }
            .themedList()
            .navigationTitle("Fontes desta obra")
            .navigationBarTitleDisplayMode(.inline)
        }
        .diagnosticScreen("manage_sources")
    }
}

/// Escolhe uma fonte, busca a obra nela e anexa o resultado.
private struct AttachSourceView: View {
    let title: String
    let onPick: (WorkSourceRef) -> Void

    @State private var filter = ""

    private var sources: [MangaSource] {
        let all = SourceRouter.shared.sources.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return filter.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        List(sources, id: \.id) { source in
            NavigationLink {
                SourceSearchPicker(source: source, initialQuery: title, onPick: onPick)
            } label: {
                HStack {
                    Text(source.name)
                    Spacer()
                    Text(LanguageCode.shortLabel(source.language)).font(.caption).foregroundStyle(Theme.inkSecondary)
                }
            }
        }
        .themedList()
        .searchable(text: $filter, prompt: "Fonte")
        .navigationTitle("Escolha a fonte")
        .diagnosticScreen("attach_source")
    }
}

private struct SourceSearchPicker: View {
    let source: MangaSource
    let initialQuery: String
    let onPick: (WorkSourceRef) -> Void

    @State private var query = ""
    @State private var results: [SourceMangaItem] = []
    @State private var isLoading = false
    @State private var error: String?

    var body: some View {
        List {
            if isLoading { ProgressView().frame(maxWidth: .infinity) }
            if let error { Text(error).foregroundStyle(Theme.critical).font(.caption) }
            ForEach(results) { item in
                Button {
                    OperationalDiagnostics.shared.activate("source_search_pick")
                    onPick(WorkSourceRef(sourceId: source.id, sourceName: source.name, remoteUrl: item.remoteUrl, title: item.title, coverUrl: item.coverUrl, languages: item.languages))
                } label: {
                    HStack(spacing: 12) {
                        AsyncMangaCover(urlString: item.coverUrl, cornerRadius: 4, referer: source.imageReferer)
                            .frame(width: 36, height: 54)
                        Text(item.title).foregroundStyle(Theme.ink)
                    }
                }
                .diagnosticControl("source_search_pick")
            }
        }
        .themedList()
        .searchable(text: $query, prompt: "Buscar em \(source.name)")
        .onSubmit(of: .search) { Task { await search() } }
        .navigationTitle(source.name)
        .task {
            guard query.isEmpty else { return }
            query = initialQuery
            await search()
        }
        .diagnosticScreen("source_search_picker")
    }

    private func search() async {
        isLoading = true
        error = nil
        do {
            results = try await source.search(query: query, page: 1).items
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}

/// Notas do usuário sobre a obra (Markdown).
struct NotesEditorSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let manga: Manga
    @State private var text = ""

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .padding(.horizontal)
                .navigationTitle("Notas")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancelar") {
                                                                      OperationalDiagnostics.shared.activate("notes_cancel")
                                                                      dismiss()
                                                                  }.diagnosticControl("notes_cancel") }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Salvar") {
                            OperationalDiagnostics.shared.activate("notes_save")
                            manga.notes = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            try? modelContext.save()
                            dismiss()
                        }
                        .diagnosticControl("notes_save")
                    }
                }
                .onAppear { text = manga.notes }
        }
        .diagnosticScreen("notes_editor")
    }
}

/// Capa em tela cheia: compartilhar, salvar, trocar por uma foto e voltar à original.
struct CoverSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let coverUrl: String?
    let referer: String?
    let manga: Manga?

    @State private var image: UIImage?
    @State private var pickerItem: PhotosPickerItem?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            VStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(Theme.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") {
                                                                  OperationalDiagnostics.shared.activate("cover_close")
                                                                  dismiss()
                                                              }.diagnosticControl("cover_close") }
                ToolbarItemGroup(placement: .bottomBar) {
                    if let image {
                        ShareLink(item: Image(uiImage: image), preview: SharePreview("Capa", image: Image(uiImage: image))) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Spacer()
                        Button {
                            OperationalDiagnostics.shared.activate("cover_save_photo")
                            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                            message = "Capa salva em Fotos"
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                        }
                        .diagnosticControl("cover_save_photo")
                        .accessibilityLabel("Salvar em Fotos")
                    }
                    if let manga {
                        Spacer()
                        PhotosPicker(selection: $pickerItem, matching: .images) {
                            Image(systemName: "photo.badge.plus")
                        }
                        .accessibilityLabel("Escolher capa")
                        if manga.customCoverPath != nil {
                            Spacer()
                            Button(role: .destructive) {
                                OperationalDiagnostics.shared.activate("cover_remove_custom")
                                CustomCoverStore.remove(manga.customCoverPath)
                                manga.customCoverPath = nil
                                try? modelContext.save()
                                dismiss()
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                            }
                            .diagnosticControl("cover_remove_custom")
                            .accessibilityLabel("Voltar à capa original")
                        }
                    }
                }
            }
        }
        .task {
            // Mostra logo a miniatura da grade e troca pela capa cheia quando ela chegar.
            guard let coverUrl else { return }
            image = ImageCache.shared.image(for: coverUrl)
            if let full = await ImageCache.shared.loadFullCover(urlString: coverUrl, referer: referer) {
                image = full
            } else if image == nil {
                image = await ImageCache.shared.load(urlString: coverUrl, referer: referer)
            }
        }
        .onChange(of: pickerItem) { _, item in
            Task {
                guard let item, let manga, let data = try? await item.loadTransferable(type: Data.self),
                      let picked = UIImage(data: data), let jpeg = picked.jpegData(compressionQuality: 0.9),
                      let name = CustomCoverStore.save(jpeg) else { return }
                CustomCoverStore.remove(manga.customCoverPath)
                manga.customCoverPath = name
                try? modelContext.save()
                image = picked
                message = "Capa personalizada salva"
            }
        }
        .diagnosticScreen("cover")
    }
}

/// Resultados da busca unificada (gênero, autor ou título tocados no detalhe).
struct SearchResultsView: View {
    @Environment(\.modelContext) private var modelContext
    let query: String
    /// Busca por tag: obras populares que têm a tag (e as outras que o usuário marcar).
    var isTag = false
    @AppStorage(Preferences.Key.languageFilter) private var filterRaw: String = Preferences.Default.languageFilter.rawValue
    @State private var feed = CatalogFeed()
    @State private var diagnosticSearch = DiagnosticSearch()

    private var filter: LanguageFilter { LanguageFilter(rawValue: filterRaw) ?? .portuguese }

    private var title: String {
        guard isTag else { return query }
        let key = GenreTags.key(for: query)
        return key.hasPrefix("~") ? query : GenreTags.label(for: key)
    }

    var body: some View {
        ScrollView {
            if isTag {
                TagChipsBar(tags: feed.availableTags, selection: Binding(get: { feed.tagFilter }, set: { feed.setTagFilter($0) }))
                    .padding(.top, 8)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105, maximum: 130), spacing: 14)], spacing: 16) {
                ForEach(feed.works) { work in
                    NavigationLink {
                        MangaDetailView(work: work).modifier(DiagnosticLinkArrival(action: diagnosticSearch.openedWork))
                    } label: {
                        MangaGridItem(work: work, filter: filter)
                    }
                    .buttonStyle(.plain)
                    .onAppear { feed.onAppear(of: work) }
                }
            }
            .padding()
            if feed.isExhausted {
                Text(feed.works.isEmpty ? (isTag ? "Nenhuma obra com essas tags." : "Nada encontrado para “\(query)”.") : "Fim dos resultados")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
                    .padding()
            } else {
                VStack(spacing: 6) {
                    ProgressView()
                    if isTag {
                        Text("\(feed.works.count) de \(feed.loadedCount) obras verificadas têm as tags")
                            .font(.caption)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
                .padding()
                .onAppear { feed.requestMore() }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task {
            guard feed.totalSources == 0 else { return }
            if isTag { feed.setTagFilter([GenreTags.key(for: query)]) }
            reload()
        }
        .onAppear { diagnosticSearch.reappear() }
        .onDisappear { diagnosticSearch.leave() }
        .onChange(of: diagnosticLoadResult, initial: true) { _, result in diagnosticSearch.loaded(result) }
        .diagnosticScreen("search_results")
    }

    private var diagnosticLoadResult: DiagnosticEvent.Result? {
        if !feed.works.isEmpty { return .success }
        guard feed.isExhausted else { return nil }
        return feed.respondingSources == 0 && feed.failedSources > 0 ? .failure : .empty
    }

    private func reload() {
        diagnosticSearch.start(screen: "search_results", search: !isTag)
        Self.configureSafety(feed, context: modelContext)
        feed.reset(filter: .all, mode: isTag ? .popular : .search(query))
    }

    static func configureSafety(_ feed: CatalogFeed, context: ModelContext) {
        let safety = LocalIdentitySafety.Gate(context: context)
        feed.canMergeIdentities = { safety.decide($0) }
    }
}
