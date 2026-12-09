import SwiftUI
import SwiftData

/// Criar, renomear, apagar e reordenar categorias da biblioteca.
struct CategoryManagerView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]

    @State private var editing: MangaCategory?
    @State private var isCreating = false
    @State private var name = ""
    @State private var deleting: MangaCategory?

    var body: some View {
        List {
            if categories.isEmpty {
                ContentUnavailableView(
                    "Nenhuma categoria",
                    systemImage: "folder",
                    description: Text("Categorias viram abas na biblioteca. Obras sem categoria ficam em “Padrão”.")
                )
            }
            ForEach(categories) { category in
                Button {
                    OperationalDiagnostics.shared.activate("category_edit")
                    name = category.name
                    editing = category
                } label: {
                    Label(category.name, systemImage: "folder")
                        .foregroundStyle(Theme.ink)
                }
                .diagnosticControl("category_edit")
                .swipeActions {
                    Button("Apagar", role: .destructive) {
                        OperationalDiagnostics.shared.activate("category_request_delete")
                        deleting = category
                    }
                }
            }
            .onMove(perform: move)
        }
        .themedList()
        .navigationTitle("Categorias")
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    OperationalDiagnostics.shared.activate("category_new")
                    name = ""
                    isCreating = true
                } label: {
                    Image(systemName: "plus")
                }
                .diagnosticControl("category_new")
                .accessibilityLabel("Nova categoria")
            }
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
        }
        .alert("Nova categoria", isPresented: $isCreating) {
            TextField("Nome", text: $name)
            Button("Cancelar", role: .cancel) { OperationalDiagnostics.shared.activate("category_cancel_create") }
            Button("Criar") {
                OperationalDiagnostics.shared.activate("category_create")
                create()
            }
        }
        .alert("Renomear categoria", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Nome", text: $name)
            Button("Cancelar", role: .cancel) { OperationalDiagnostics.shared.activate("category_cancel_edit") }
            Button("Salvar") {
                OperationalDiagnostics.shared.activate("category_save")
                let trimmed = name.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { editing?.name = trimmed }
                try? modelContext.save()
            }
        }
        .confirmationDialog(
            "Apagar “\(deleting?.name ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Apagar categoria", role: .destructive) {
                OperationalDiagnostics.shared.activate("category_delete")
                if let deleting { delete(deleting) }
            }
        } message: {
            Text("As obras não saem da biblioteca; as que ficarem sem categoria vão para “Padrão”.")
        }
        .diagnosticScreen("category_manager")
    }

    private func create() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !categories.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
        modelContext.insert(MangaCategory(name: trimmed, order: (categories.map(\.order).max() ?? -1) + 1))
        try? modelContext.save()
    }

    private func move(from source: IndexSet, to destination: Int) {
        var list = categories
        list.move(fromOffsets: source, toOffset: destination)
        for (index, category) in list.enumerated() where category.order != index {
            category.order = index
        }
        try? modelContext.save()
    }

    private func delete(_ category: MangaCategory) {
        let id = category.id
        let mangas = (try? modelContext.fetch(FetchDescriptor<Manga>())) ?? []
        for manga in mangas where manga.categoryIds.contains(id) {
            manga.categoryIds.removeAll { $0 == id }
        }
        if LibrarySettings.shared.defaultCategory == id { LibrarySettings.shared.defaultCategory = "" }
        modelContext.delete(category)
        try? modelContext.save()
    }
}

/// Escolher as categorias de uma ou mais obras.
struct CategoryPickerSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]

    let mangas: [Manga]
    @State private var selected: Set<String>
    @State private var newName = ""
    @State private var isCreating = false

    init(mangas: [Manga]) {
        self.mangas = mangas
        // Com várias obras, começa com as categorias que todas têm em comum.
        let sets = mangas.map { Set($0.categoryIds) }
        _selected = State(initialValue: sets.dropFirst().reduce(sets.first ?? []) { $0.intersection($1) })
    }

    var body: some View {
        NavigationStack {
            List {
                if categories.isEmpty {
                    Text("Nenhuma categoria criada ainda.")
                        .foregroundStyle(Theme.inkSecondary)
                }
                ForEach(categories) { category in
                    Button {
                        OperationalDiagnostics.shared.activate("category_picker_toggle")
                        if selected.contains(category.id) { selected.remove(category.id) } else { selected.insert(category.id) }
                    } label: {
                        HStack {
                            Text(category.name).foregroundStyle(Theme.ink)
                            Spacer()
                            Image(systemName: selected.contains(category.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(category.id) ? Theme.accent : Theme.inkSecondary)
                        }
                    }
                    .diagnosticControl("category_picker_toggle")
                }
                Button {
                    OperationalDiagnostics.shared.activate("category_picker_new")
                    isCreating = true
                } label: {
                    Label("Nova categoria", systemImage: "plus")
                }
                .diagnosticControl("category_picker_new")
            }
            .themedList()
            .navigationTitle(mangas.count == 1 ? "Categorias" : "Categorias de \(mangas.count) obras")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        OperationalDiagnostics.shared.activate("category_picker_cancel")
                        dismiss()
                    }
                    .diagnosticControl("category_picker_cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        OperationalDiagnostics.shared.activate("category_picker_save")
                        let ids = categories.map(\.id).filter(selected.contains)
                        for manga in mangas { manga.categoryIds = ids }
                        try? modelContext.save()
                        dismiss()
                    }
                    .diagnosticControl("category_picker_save")
                }
            }
            .alert("Nova categoria", isPresented: $isCreating) {
                TextField("Nome", text: $newName)
                Button("Cancelar", role: .cancel) { OperationalDiagnostics.shared.activate("category_picker_cancel_create") }
                Button("Criar") {
                    OperationalDiagnostics.shared.activate("category_picker_create")
                    let trimmed = newName.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.isEmpty else { return }
                    let category = MangaCategory(name: trimmed, order: (categories.map(\.order).max() ?? -1) + 1)
                    modelContext.insert(category)
                    selected.insert(category.id)
                    newName = ""
                }
            }
        }
        .presentationDetents([.medium, .large])
        .diagnosticScreen("category_picker")
    }
}

/// Folha "Filtrar · Ordenar · Exibição" da biblioteca.
struct LibrarySettingsSheet: View {
    @Bindable var settings: LibrarySettings
    /// Tags das obras da biblioteca, com quantas obras têm cada uma.
    var tags: [GenreTags.Count] = []
    @State private var tab = 0

    var body: some View {
        NavigationStack {
            Form {
                Picker("", selection: diagnosticBinding($tab, "categorys_tab")) {
                    Text("Filtrar").tag(0)
                    Text("Ordenar").tag(1)
                    Text("Exibição").tag(2)
                }
                .diagnosticControl("categorys_tab")
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)

                switch tab {
                case 0:
                    Section {
                        triRow("Não lidos", $settings.filterUnread)
                        triRow("Iniciados", $settings.filterStarted)
                        triRow("Completos", $settings.filterCompleted)
                        triRow("Com marcador", $settings.filterBookmarked)
                        triRow("Baixados", $settings.filterDownloaded)
                        triRow("Rastreados", $settings.filterTracked)
                    } footer: {
                        Text("Toque para alternar: incluir ✓, excluir ✕ ou ignorar.")
                    }
                    Section {
                        NavigationLink {
                            TagPickerList(
                                tags: tags,
                                selection: $settings.filterTags,
                                footer: "Aparecem só as obras da biblioteca com todas as tags marcadas."
                            )
                        } label: {
                            LabeledContent("Tags", value: settings.filterTags.isEmpty
                                ? "Todas"
                                : settings.filterTags.map(GenreTags.label(for:)).sorted().joined(separator: ", "))
                        }
                    }
                case 1:
                    Section {
                        ForEach(LibrarySort.allCases) { option in
                            Button {
                                OperationalDiagnostics.shared.activate("library_sort")
                                if settings.sort == option {
                                    if option == .random { settings.randomSeed += 1 } else { settings.ascending.toggle() }
                                } else {
                                    settings.sort = option
                                }
                            } label: {
                                HStack {
                                    Text(option.title).foregroundStyle(Theme.ink)
                                    Spacer()
                                    if settings.sort == option {
                                        Image(systemName: option == .random ? "shuffle" : (settings.ascending ? "arrow.up" : "arrow.down"))
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                            }
                            .diagnosticControl("library_sort")
                        }
                    }
                default:
                    Section("Modo") {
                        Picker("Exibição", selection: diagnosticBinding($settings.displayMode, "categorys_display_mode")) {
                            ForEach(LibraryDisplayMode.allCases) { Text($0.title).tag($0) }
                        }
                        .diagnosticControl("categorys_display_mode")
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    if settings.displayMode != .list {
                        Section("Colunas") {
                            Stepper(settings.portraitColumns == 0 ? "Retrato: automático" : "Retrato: \(settings.portraitColumns)", value: diagnosticBinding($settings.portraitColumns, "categorys_portrait_columns"), in: 0...8)
                            .diagnosticControl("categorys_portrait_columns")
                            Stepper(settings.landscapeColumns == 0 ? "Paisagem: automático" : "Paisagem: \(settings.landscapeColumns)", value: diagnosticBinding($settings.landscapeColumns, "categorys_landscape_columns"), in: 0...12)
                            .diagnosticControl("categorys_landscape_columns")
                        }
                    }
                    Section("Selos") {
                        Toggle("Não lidos", isOn: diagnosticBinding($settings.showUnreadBadge, "categorys_show_unread_badge"))
                        .diagnosticControl("categorys_show_unread_badge")
                        Toggle("Baixados", isOn: diagnosticBinding($settings.showDownloadBadge, "categorys_show_download_badge"))
                        .diagnosticControl("categorys_show_download_badge")
                        Toggle("Idioma", isOn: diagnosticBinding($settings.showLanguageBadge, "categorys_show_language_badge"))
                        .diagnosticControl("categorys_show_language_badge")
                    }
                    Section("Outros") {
                        Toggle("Botão continuar lendo", isOn: diagnosticBinding($settings.showContinueButton, "categorys_show_continue_button"))
                        .diagnosticControl("categorys_show_continue_button")
                        Toggle("Mostrar abas de categorias", isOn: diagnosticBinding($settings.showCategoryTabs, "categorys_show_category_tabs"))
                        .diagnosticControl("categorys_show_category_tabs")
                    }
                }
            }
            .themedList()
            .navigationTitle("Biblioteca")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .diagnosticScreen("library_settings")
    }

    private func triRow(_ title: String, _ value: Binding<TriState>) -> some View {
        Button {
            OperationalDiagnostics.shared.activate("library_filter_cycle")
            value.wrappedValue = value.wrappedValue.next
        } label: {
            HStack {
                Image(systemName: value.wrappedValue.symbol)
                    .foregroundStyle(value.wrappedValue == .exclude ? Theme.critical : Theme.accent)
                Text(title).foregroundStyle(Theme.ink)
            }
        }
        .diagnosticControl("library_filter_cycle")
    }
}
