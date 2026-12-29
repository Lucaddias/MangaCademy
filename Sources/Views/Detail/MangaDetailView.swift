import SwiftUI
import SwiftData

public struct MangaDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @AppStorage(Preferences.Key.languageFilter) private var filterRaw: String = Preferences.Default.languageFilter.rawValue
    @Query private var libraryMatches: [Manga]
    @Query private var chapterStates: [Chapter]
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]

    @State private var model: WorkDetailViewModel
    @State private var readerOpening: OperationalDiagnostics.Operation?
    @State private var readingChapter: SourceChapterItem?
    @State private var showAllSynopsis = false
    /// Lista de capítulos de obras fora da biblioteca (das da biblioteca, vem do banco).
    @State private var localFlags = ChapterListFlags.globalDefault
    @State private var selecting = false
    @State private var selected: Set<String> = []

    @State private var showChapterOptions = false
    @State private var showScanlators = false
    @State private var showSources = false
    @State private var showNotes = false
    @State private var showCover = false
    @State private var categoryTargets: [Manga] = []
    @State private var confirmRemoval = false
    @State private var duplicate: Manga?
    @State private var searchQuery: SearchRequest?
    @State private var downloadVersion = 0
    @State private var webTarget: WebTarget?
    /// "Marcar todos como lidos" (true) ou "Desmarcar todos" (false) esperando confirmação.
    @State private var bulkRead: Bool?
    /// O cabeçalho (com o título) está na tela; quando sai, o título vai para a barra.
    @State private var headerVisible = true

    private let mangaId: String

    public init(work: UnifiedWork) {
        _model = State(initialValue: WorkDetailViewModel(work: work))
        mangaId = work.id
        let refIds = work.refs.map(\.id)
        _libraryMatches = Query(filter: #Predicate<Manga> { refIds.contains($0.id) })
        _chapterStates = Query(filter: #Predicate<Chapter> { refIds.contains($0.mangaId) })
    }

    /// Abre uma obra a partir de uma única fonte (ex.: histórico).
    public init(sourceId: String, remoteUrl: String, title: String, coverUrl: String?) {
        let ref = WorkSourceRef(
            sourceId: sourceId,
            sourceName: SourceRouter.shared.sourceName(id: sourceId),
            remoteUrl: remoteUrl,
            title: title,
            coverUrl: coverUrl,
            languages: []
        )
        self.init(work: UnifiedWork(ref: ref))
    }

    private var filter: LanguageFilter { LanguageFilter(rawValue: filterRaw) ?? .portuguese }
    private var localManga: Manga? { libraryMatches.first }
    private var isFavorited: Bool { localManga?.isFavorite ?? false }
    /// Id usado para progresso de leitura: o da biblioteca (se já salva) ou o da obra.
    private var progressId: String { localManga?.id ?? mangaId }

    private var progress: ChapterProgress {
        ChapterProgress(records: chapterStates, mangaId: progressId)
    }

    private var flags: ChapterListFlags {
        get { localManga.map { ChapterListFlags(rawValue: $0.chapterFlags) } ?? localFlags }
        nonmutating set {
            if let localManga {
                localManga.chapterFlags = newValue.rawValue
                try? modelContext.save()
            } else {
                localFlags = newValue
            }
        }
    }

    private var flagsBinding: Binding<ChapterListFlags> {
        Binding(get: { flags }, set: { flags = $0 })
    }

    /// Capa escolhida pelo usuário, se houver.
    private var coverUrl: String? {
        CustomCoverStore.url(for: localManga?.customCoverPath)?.absoluteString ?? model.coverUrl
    }

    /// Capítulos como aparecem na tela (filtros e ordem do usuário).
    private var visibleChapters: [SourceChapterItem] {
        _ = downloadVersion
        let progress = progress
        return flags.apply(
            model.chapters,
            isRead: progress.isRead,
            isBookmarked: progress.isBookmarked,
            isDownloaded: { DownloadStore.shared.isDownloaded($0, mangaId: progressId) }
        )
    }

    public var body: some View {
        List {
            if model.isAdult {
                blockedNotice
                    .listRowSeparator(.hidden)
            } else {
                Group {
                    header
                        .onAppear { headerVisible = true }
                        .onDisappear { headerVisible = false }
                    genresRow
                    synopsis
                    notesRow
                    blockedBanner
                    languageSection
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: Theme.Space.s, leading: 0, bottom: Theme.Space.s, trailing: 0))
                chapterSection
            }
        }
        .listStyle(.plain)
        .themedList()
        .navigationTitle(model.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .hidesTabBar()
        .refreshable {
            for ref in model.blockedRefs {
                SourceRouter.shared.resetHealth(for: ref.sourceId)
            }
            // Puxar para atualizar pergunta ao servidor mesmo dentro da janela do cache HTTP.
            await HTTPClient.$cacheMode.withValue(.revalidate) { await model.reload() }
            model.syncLibrary(localManga, context: modelContext)
        }
        .fullScreenCover(item: $readingChapter) { chapter in
            let list = model.chapters
            ReaderView(
                mangaId: progressId,
                mangaTitle: model.displayTitle,
                chapters: list,
                initialChapterIndex: list.firstIndex(where: { $0.id == chapter.id }) ?? 0,
                coverUrl: coverUrl
            )
            .environment(\.diagnosticReaderOpening, readerOpening)
        }
        .sheet(item: $webTarget) { target in
            SourceWebView(title: target.title, url: target.url) {
                for ref in model.blockedRefs {
                    SourceRouter.shared.resetHealth(for: ref.sourceId)
                }
                Task { await model.reload() }
            }
        }
        .sheet(isPresented: $showChapterOptions) {
            ChapterOptionsSheet(flags: flagsBinding)
        }
        .sheet(isPresented: $showScanlators) {
            ScanlatorFilterSheet(
                scanlators: model.allScanlators,
                sourceIds: model.chapterSourceIds,
                excluded: Binding(get: { model.excluded }, set: { model.setExcluded($0, manga: localManga, context: modelContext) }),
                preferredSourceId: Binding(get: { model.preferredSourceId }, set: { model.setPreferredSource($0, manga: localManga, context: modelContext) }),
                canSave: localManga != nil
            )
        }
        .sheet(isPresented: $showSources) {
            ManageSourcesSheet(model: model, onChange: { model.syncLibrary(localManga, force: true, context: modelContext) }, onCoverChange: { ref in model.setCover(of: ref, manga: localManga, context: modelContext) })
        }
        .sheet(isPresented: $showNotes) {
            if let localManga { NotesEditorSheet(manga: localManga) }
        }
        .sheet(isPresented: $showCover) {
            CoverSheet(
                coverUrl: coverUrl,
                referer: model.coverReferer,
                manga: localManga
            )
        }
        .sheet(isPresented: Binding(get: { !categoryTargets.isEmpty }, set: { if !$0 { categoryTargets = [] } })) {
            CategoryPickerSheet(mangas: categoryTargets)
        }
        .navigationDestination(item: $searchQuery) { request in
            SearchResultsView(query: request.query, isTag: request.isTag)
        }
        .confirmationDialog("Remover da biblioteca?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Remover", role: .destructive) {
                OperationalDiagnostics.shared.activate("work_confirm_remove")
                if let localManga { LibraryActions.removeFromLibrary(localManga, context: modelContext) }
            }
        } message: {
            Text("O progresso de leitura continua salvo.")
        }
        .confirmationDialog(
            bulkRead == true ? "Marcar os \(visibleChapters.count) capítulos como lidos?" : "Desmarcar os \(visibleChapters.count) capítulos?",
            isPresented: Binding(get: { bulkRead != nil }, set: { if !$0 { bulkRead = nil } }),
            titleVisibility: .visible,
            presenting: bulkRead
        ) { read in
            Button(read ? "Marcar como lidos" : "Desmarcar", role: read ? nil : .destructive) {
                OperationalDiagnostics.shared.activate("work_confirm_bulk_read")
                ChapterStore.setRead(read, chapters: visibleChapters, mangaId: progressId, mangaTitle: model.displayTitle, context: modelContext)
            }
            Button("Cancelar", role: .cancel) { OperationalDiagnostics.shared.activate("work_cancel_bulk_read") }
        } message: { read in
            Text(read ? "Vale para os capítulos que aparecem na lista." : "O progresso de leitura destes capítulos será perdido.")
        }
        .confirmationDialog(
            "Parece que esta obra já está na biblioteca",
            isPresented: Binding(get: { duplicate != nil }, set: { if !$0 { duplicate = nil } }),
            titleVisibility: .visible
        ) {
            if let duplicate {
                Button("Unificar com “\(duplicate.title)”") {
                    OperationalDiagnostics.shared.activate("work_merge_duplicate")
                    model.unify(into: duplicate, context: modelContext)
                }
            }
            Button("Adicionar mesmo assim") {
                OperationalDiagnostics.shared.activate("work_add_duplicate")
                addToLibrary()
            }
            Button("Cancelar", role: .cancel) { OperationalDiagnostics.shared.activate("work_cancel_duplicate") }
        } message: {
            Text("Unificar junta as fontes desta obra à que já está salva.")
        }
        .task {
            if let localManga {
                model.excluded = Set(localManga.excludedScanlators)
                model.preferredSourceId = localManga.preferredSourceId
            }
            model.seedLocalSnapshot(
                records: chapterStates,
                mangaId: progressId,
                filter: filter,
                savedLanguage: localManga?.preferredLanguage
            )
            await model.load(filter: filter, savedLanguage: localManga?.preferredLanguage)
            model.syncLibrary(localManga, context: modelContext)
        }
        .onChange(of: chapterStates.count) { _, _ in
            if !model.hasRemoteChapters {
                model.seedLocalSnapshot(
                    records: chapterStates,
                    mangaId: progressId,
                    filter: filter,
                    savedLanguage: localManga?.preferredLanguage
                )
            }
        }
        .onChange(of: model.selectedLanguage) { _, newValue in
            guard model.canPersistSelectedLanguage else { return }
            if let local = localManga, let newValue,
               model.didUserPickLanguage || local.preferredLanguage == nil,
               local.preferredLanguage != newValue {
                local.preferredLanguage = newValue
                ChapterStore.refreshUnreadCount(manga: local, context: modelContext)
                try? modelContext.save()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .downloadsChanged)) { _ in downloadVersion += 1 }
        .diagnosticScreen("work_detail")
    }

    // MARK: - Barra

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // O título já está no cabeçalho; na barra só aparece depois que ele sai da tela
        ToolbarItem(placement: .principal) {
            Text(model.displayTitle)
                .font(.headline)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .opacity(headerVisible ? 0 : 1)
                .animation(.easeInOut(duration: 0.2), value: headerVisible)
                .accessibilityHidden(headerVisible)
        }
        if selecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button("OK") {
                    OperationalDiagnostics.shared.activate("work_end_selection")
                    selecting = false
                    selected = []
                }
                .diagnosticControl("work_end_selection")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    OperationalDiagnostics.shared.activate("work_selection_mark_read")
                    markSelection(read: true)
                } label: {
                    Image(systemName: "checkmark.circle")
                }
                .diagnosticControl("work_selection_mark_read")
                .accessibilityLabel("Marcar como lidos")
                Spacer()
                Button {
                    OperationalDiagnostics.shared.activate("work_selection_download")
                    let chosen = model.chapters.filter { selected.contains($0.id) }
                    DownloadManager.shared.enqueue(chosen, mangaId: progressId, mangaTitle: model.displayTitle)
                    selected = []
                } label: {
                    Image(systemName: "arrow.down.circle")
                }
                .diagnosticControl("work_selection_download")
                .accessibilityLabel("Baixar")
                Spacer()
                Button {
                    OperationalDiagnostics.shared.activate("work_selection_delete_download")
                    DownloadManager.shared.delete(model.chapters.filter { selected.contains($0.id) }, mangaId: progressId)
                    selected = []
                } label: {
                    Image(systemName: "trash")
                }
                .diagnosticControl("work_selection_delete_download")
                .accessibilityLabel("Apagar downloads")
                Spacer()
                Button {
                    OperationalDiagnostics.shared.activate("work_selection_mark_unread")
                    markSelection(read: false)
                } label: {
                    Image(systemName: "circle")
                }
                .diagnosticControl("work_selection_mark_unread")
                .accessibilityLabel("Marcar como não lidos")
                Spacer()
                Button {
                    OperationalDiagnostics.shared.activate("work_selection_bookmark")
                    applyToSelection { ChapterStore.setBookmarked(true, chapter: $0, mangaId: progressId, context: modelContext) }
                } label: {
                    Image(systemName: "bookmark")
                }
                .diagnosticControl("work_selection_bookmark")
                .accessibilityLabel("Marcar")
                Spacer()
                Button {
                    OperationalDiagnostics.shared.activate("work_selection_mark_previous")
                    if let last = model.chapters.last(where: { selected.contains($0.id) }) {
                        ChapterStore.markPreviousRead(before: last, in: model.chapters, mangaId: progressId, mangaTitle: model.displayTitle, context: modelContext)
                    }
                    selected = []
                } label: {
                    Image(systemName: "text.badge.checkmark")
                }
                .diagnosticControl("work_selection_mark_previous")
                .accessibilityLabel("Marcar anteriores como lidos")
            }
        } else if !model.isAdult {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Próximo capítulo") {
                        OperationalDiagnostics.shared.activate("work_download_next")
                        download(.next(1))
                    }
                    Button("Próximos 5") {
                        OperationalDiagnostics.shared.activate("work_download_next_five")
                        download(.next(5))
                    }
                    Button("Próximos 10") {
                        OperationalDiagnostics.shared.activate("work_download_next_ten")
                        download(.next(10))
                    }
                    Button("Não lidos") {
                        OperationalDiagnostics.shared.activate("work_download_unread")
                        download(.unread)
                    }
                    Button("Marcados") {
                        OperationalDiagnostics.shared.activate("work_download_bookmarked")
                        download(.bookmarked)
                    }
                    Button("Todos") {
                        OperationalDiagnostics.shared.activate("work_download_all")
                        download(.all)
                    }
                } label: {
                    Image(systemName: "arrow.down.circle")
                }
                .accessibilityLabel("Baixar capítulos")
                .disabled(model.chapters.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let url = webURL {
                        ShareLink(item: url) { Label("Compartilhar", systemImage: "square.and.arrow.up") }
                        Button {
                            OperationalDiagnostics.shared.activate("work_open_web")
                            openURL(url)
                        } label: { Label("Abrir no navegador", systemImage: "safari") }
                    }
                    if isFavorited, let localManga {
                        Button {
                            OperationalDiagnostics.shared.activate("work_edit_categories")
                            categoryTargets = [localManga]
                        } label: { Label("Editar categorias", systemImage: "folder") }
                        Button {
                            OperationalDiagnostics.shared.activate("work_menu_notes")
                            showNotes = true
                        } label: { Label("Notas", systemImage: "note.text") }
                    }
                    Button {
                        OperationalDiagnostics.shared.activate("work_menu_sources")
                        showSources = true
                    } label: { Label("Fontes desta obra", systemImage: "square.stack") }
                    Button {
                        OperationalDiagnostics.shared.activate("work_scanlators")
                        showScanlators = true
                    } label: { Label("Scans e fonte preferida", systemImage: "person.2") }
                    Button {
                        OperationalDiagnostics.shared.activate("work_select_chapters")
                        if !model.chapters.isEmpty { selecting = true }
                    } label: { Label("Selecionar capítulos", systemImage: "checkmark.circle") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private var webURL: URL? {
        guard let ref = model.work.refs.first, let source = SourceRouter.shared.getSource(id: ref.sourceId) else { return nil }
        if ref.remoteUrl.hasPrefix("http") { return URL(string: ref.remoteUrl) }
        return URL(string: source.baseUrl + (ref.remoteUrl.hasPrefix("/") ? "" : "/") + ref.remoteUrl)
    }

    // MARK: - Cabeçalho

    private var header: some View {
        HStack(alignment: .top, spacing: Theme.Space.l) {
            Button {
                OperationalDiagnostics.shared.activate("work_open_cover")
                showCover = true
            } label: {
                // Moldura fixa: capas largas são cortadas em vez de vazar para a margem
                Color.clear
                    .frame(width: 110, height: 165)
                    .overlay {
                        AsyncMangaCover(urlString: coverUrl, cornerRadius: Theme.Radius.cover, referer: localManga?.customCoverPath == nil ? model.coverReferer : nil)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.cover))
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.cover)
                            .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    }
            }
            .diagnosticControl("work_open_cover")
            .buttonStyle(.plain)
            .accessibilityLabel("Ver capa")

            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text(model.displayTitle)
                    .textRole(.title)
                    .lineLimit(3)
                    .contextMenu {
                        Button {
                            OperationalDiagnostics.shared.activate("work_copy_title")
                            UIPasteboard.general.string = model.displayTitle
                        } label: { Label("Copiar título", systemImage: "doc.on.doc") }
                        Button {
                            OperationalDiagnostics.shared.activate("work_search_title")
                            searchQuery = SearchRequest(query: model.displayTitle)
                        } label: { Label("Buscar em todas as fontes", systemImage: "magnifyingglass") }
                    }

                credits

                HStack(spacing: 6) {
                    BadgeView(statusText, color: statusColor)
                    Button {
                        OperationalDiagnostics.shared.activate("work_show_sources")
                        showSources = true
                    } label: {
                        BadgeView(model.knownSourceCount <= 1 ? (model.work.refs.first?.sourceName ?? "") : "\(model.knownSourceCount) fontes", color: Theme.inkSecondary)
                    }
                    .diagnosticControl("work_show_sources")
                    .buttonStyle(.plain)
                    .accessibilityHint("Mostra as fontes desta obra")
                }

                Spacer(minLength: Theme.Space.xs)

                Button {
                    OperationalDiagnostics.shared.activate("work_toggle_favorite")
                    toggleFavorite()
                } label: {
                    Label(isFavorited ? "Na biblioteca" : "Adicionar", systemImage: isFavorited ? "heart.fill" : "heart")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Space.s)
                        .foregroundStyle(isFavorited ? Theme.accent : Theme.ink)
                        .background(isFavorited ? Theme.accentSoft : Theme.fill, in: Capsule())
                        .contentShape(Capsule())
                }
                .diagnosticControl("work_toggle_favorite")
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Theme.Space.margin)
    }

    /// Autor e artista sem rótulo: o toque busca o nome em todas as fontes.
    @ViewBuilder
    private var credits: some View {
        let author = model.detail?.author.flatMap { $0.isEmpty ? nil : $0 }
        let artist = model.detail?.artist.flatMap { $0.isEmpty || $0 == author ? nil : $0 }
        if author != nil || artist != nil {
            VStack(alignment: .leading, spacing: 2) {
                if let author {
                    Button {
                        OperationalDiagnostics.shared.activate("work_search_author")
                        searchQuery = SearchRequest(query: author)
                    } label: {
                        Text(author).textRole(.meta).lineLimit(1)
                    }
                    .diagnosticControl("work_search_author")
                    .buttonStyle(.plain)
                    .accessibilityLabel("Autor: \(author)")
                }
                if let artist {
                    Button {
                        OperationalDiagnostics.shared.activate("work_search_artist")
                        searchQuery = SearchRequest(query: artist)
                    } label: {
                        Text(artist).textRole(.meta).lineLimit(1)
                    }
                    .diagnosticControl("work_search_artist")
                    .buttonStyle(.plain)
                    .accessibilityLabel("Artista: \(artist)")
                }
            }
        }
    }

    private var statusText: String {
        switch model.detail?.status ?? 0 {
        case 1: return "Em lançamento"
        case 2: return "Completo"
        case 3: return "Cancelado"
        case 4: return "Em hiato"
        default: return "Status desconhecido"
        }
    }

    /// Em lançamento é o normal e fica neutro; cor só para o que foge disso.
    private var statusColor: Color {
        switch model.detail?.status ?? 0 {
        case 2: return Theme.positive
        case 3: return Theme.critical
        case 4: return Theme.caution
        default: return Theme.inkSecondary
        }
    }

    /// Obra com conteúdo +18 bloqueado permanentemente.
    private var blockedNotice: some View {
        VStack(spacing: 12) {
            Image(systemName: "eye.slash")
                .font(.largeTitle)
                .foregroundStyle(Theme.inkTertiary)
            Text("Conteúdo +18 bloqueado")
                .textRole(.section)
            Text("Esta obra foi ocultada porque contém conteúdo adulto (+18).")
                .textRole(.meta)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.top, 80)
    }

    @ViewBuilder
    private var genresRow: some View {
        if let genres = model.detail?.genres, !genres.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(genres, id: \.self) { genre in
                        Button {
                            OperationalDiagnostics.shared.activate("work_search_genre")
                            searchQuery = SearchRequest(query: genre, isTag: true)
                        } label: {
                            BadgeView(genre, color: Theme.inkSecondary)
                        }
                        .diagnosticControl("work_search_genre")
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Space.margin)
            }
        }
    }

    @ViewBuilder
    private var synopsis: some View {
        if let desc = model.detail?.description, !desc.isEmpty {
            // Sem o rótulo "Sinopse": o texto se explica sozinho
            Text(Self.markdown(desc))
                .textRole(.meta)
                .lineLimit(showAllSynopsis ? nil : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation { showAllSynopsis.toggle() } }
                .accessibilityHint(showAllSynopsis ? "Recolhe a sinopse" : "Mostra a sinopse inteira")
                .padding(.horizontal, Theme.Space.margin)
        }
    }

    /// Sinopse em Markdown quando der; senão, texto puro.
    static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    @ViewBuilder
    private var notesRow: some View {
        if let notes = localManga?.notes, !notes.isEmpty {
            Button {
                OperationalDiagnostics.shared.activate("work_open_notes")
                showNotes = true
            } label: {
                Label {
                    Text(Self.markdown(notes))
                        .textRole(.meta)
                        .lineLimit(4)
                } icon: {
                    Image(systemName: "note.text")
                        .foregroundStyle(Theme.caution)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.Space.m)
                .background(Theme.caution.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
            }
            .diagnosticControl("work_open_notes")
            .buttonStyle(.plain)
            .accessibilityLabel("Notas")
            .padding(.horizontal, Theme.Space.margin)
        }
    }

    // MARK: - Idiomas

    /// Idiomas só quando há escolha a fazer; com um idioma só, ele aparece no cabeçalho dos capítulos.
    @ViewBuilder
    private var languageSection: some View {
        if model.languages.count > 1 || !model.failures.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if model.languages.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Theme.Space.s) {
                            ForEach(model.languages, id: \.self) { language in
                                languageChip(language)
                            }
                        }
                        .padding(.horizontal, Theme.Space.margin)
                    }
                }

                if !model.failures.isEmpty {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            ForEach(model.failures, id: \.self) { failure in
                                Text(failure)
                                    .textRole(.caption)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.top, Theme.Space.xs)
                    } label: {
                        Label("\(model.failures.count) \(model.failures.count == 1 ? "fonte falhou" : "fontes falharam")", systemImage: "exclamationmark.triangle")
                            .textRole(.meta)
                            .foregroundStyle(Theme.caution)
                    }
                    .tint(Theme.inkTertiary)
                    .padding(.horizontal, Theme.Space.margin)
                }
            }
        }
    }

    private func languageChip(_ language: String) -> some View {
        let selected = model.selectedLanguage == language
        let pending = model.isPendingLanguage(language)
        // Idioma ainda não consultado: mostra a estimativa do grafo e carrega ao tocar.
        let count = pending ? (model.estimatedCount(for: language) ?? 0) : (model.chaptersByLanguage[language]?.count ?? 0)
        return Button {
            OperationalDiagnostics.shared.activate("work_pick_language")
            withAnimation(.snappy) { model.pickLanguage(language) }
        } label: {
            Chip(title: LanguageCode.displayName(language), count: pending ? model.estimatedCount(for: language) : count, isSelected: selected, muted: pending && !selected)
        }.diagnosticControl("work_pick_language")
        .buttonStyle(.plain)
        .accessibilityLabel(pending
            ? "\(LanguageCode.displayName(language)), cerca de \(count) capítulos, toque para carregar"
            : "\(LanguageCode.displayName(language)), \(count) capítulos")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Capítulos

    @ViewBuilder
    private var chapterSection: some View {
        let chapters = visibleChapters
        let progress = progress
        let flags = flags
        let totalMissing = flags.hideMissing ? 0 : missingTotal(model.chapters)

        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chapters.count == 1 ? "1 capítulo" : "\(chapters.count) capítulos")
                        .textRole(.section)
                    if model.languages.count == 1, let language = model.selectedLanguage {
                        Text(LanguageCode.displayName(language))
                            .textRole(.caption)
                    }
                    if model.knownSourceCount > 1, let language = model.selectedLanguage,
                       let source = model.sourceSummary(for: language) {
                        // Uma fonte por idioma: a com mais capítulos; as outras ficam de reserva.
                        Text(source.reserves > 0
                             ? "\(source.name) · \(source.reserves) \(source.reserves == 1 ? "reserva" : "reservas")"
                             : source.name)
                            .textRole(.caption)
                            .lineLimit(1)
                    }
                }
                if model.isLoading {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                if !chapters.isEmpty {
                    let readCount = chapters.filter(progress.isRead).count
                    Menu {
                        Button {
                            OperationalDiagnostics.shared.activate("work_mark_all_read")
                            bulkRead = true
                        } label: { Label("Marcar todos como lidos", systemImage: "checkmark.circle") }
                            .disabled(readCount == chapters.count)
                        Button {
                            OperationalDiagnostics.shared.activate("work_mark_all_unread")
                            bulkRead = false
                        } label: { Label("Desmarcar todos", systemImage: "circle") }
                            .disabled(readCount == 0)
                    } label: {
                        Image(systemName: "checklist")
                    }
                    .accessibilityLabel("Marcar ou desmarcar todos")
                }
                Button {
                    OperationalDiagnostics.shared.activate("work_chapter_options")
                    showChapterOptions = true
                } label: {
                    Image(systemName: flags.hasActiveFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .diagnosticControl("work_chapter_options")
                .accessibilityLabel("Filtrar e ordenar capítulos")
            }
            .font(.body)
            .foregroundStyle(Theme.ink)
            .buttonStyle(.borderless)

            if let next = nextChapterToRead(model.chapters, progress: progress) {
                let label = continueLabel(next, progress: progress)
                Button {
                    OperationalDiagnostics.shared.activate("work_continue_reading")
                    readerOpening = OperationalDiagnostics.shared.begin("open_reader_to_first_page", screen: "work_detail")
                    readingChapter = next
                } label: {
                    HStack(spacing: Theme.Space.s) {
                        Image(systemName: "play.fill")
                        Text(label.verb).fontWeight(.semibold)
                        Text(label.detail)
                            .lineLimit(1)
                            .opacity(0.8)
                    }
                    .font(.subheadline)
                    .foregroundStyle(Theme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Theme.Space.m)
                    .background(Theme.accent, in: Capsule())
                    .contentShape(Capsule())
                }
                .diagnosticControl("work_continue_reading")
                .buttonStyle(.plain)
                .accessibilityLabel(label.spoken)
            }
            if totalMissing > 0 {
                Label("\(totalMissing) \(totalMissing == 1 ? "capítulo faltando" : "capítulos faltando")", systemImage: "exclamationmark.triangle")
                    .textRole(.caption)
                    .foregroundStyle(Theme.caution)
            }
        }
        .padding(.horizontal, Theme.Space.margin)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: Theme.Space.l, leading: 0, bottom: Theme.Space.s, trailing: 0))

        if chapters.isEmpty {
            Group {
                if model.isLoading && model.chapters.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(Theme.Space.xl)
                } else if model.hasLoaded {
                    VStack(spacing: Theme.Space.m) {
                        Text(emptyChaptersText)
                            .textRole(.meta)
                        if model.chapters.isEmpty {
                            Button("Tentar de novo") {
                                OperationalDiagnostics.shared.activate("work_retry_chapters")
                                Task { await model.reload() }
                            }
                            .diagnosticControl("work_retry_chapters")
                            .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(Theme.Space.xl)
                }
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else {
            ForEach(Array(chapters.enumerated()), id: \.element.id) { offset, ch in
                chapterRow(ch, progress: progress, flags: flags)
                if !flags.hideMissing, flags.sort == .number, offset + 1 < chapters.count {
                    let gap = ChapterGaps.missing(between: ch.chapterNumber, and: chapters[offset + 1].chapterNumber)
                    if gap > 0 {
                        Text("— \(gap) \(gap == 1 ? "capítulo faltando" : "capítulos faltando") —")
                            .font(.caption2)
                            .foregroundStyle(Theme.caution)
                            .frame(maxWidth: .infinity)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }
            }
        }
    }

    private var emptyChaptersText: String {
        if !model.chapters.isEmpty || !model.rawChapters.isEmpty { return "Nenhum capítulo com esses filtros." }
        if !model.failures.isEmpty {
            return model.loadedSourceCount > 0
                ? "Nenhum capítulo acessível nas fontes consultadas; algumas consultas falharam."
                : "Não foi possível carregar os capítulos. Confira os erros das fontes e tente novamente."
        }
        return "Nenhum capítulo acessível nas fontes desta obra."
    }

    private func chapterRow(_ ch: SourceChapterItem, progress: ChapterProgress, flags: ChapterListFlags) -> some View {
        let isRead = progress.isRead(ch)
        let isBookmarked = progress.isBookmarked(ch)
        return Button {
            OperationalDiagnostics.shared.activate("work_chapter_row")
            if selecting {
                if selected.contains(ch.id) { selected.remove(ch.id) } else { selected.insert(ch.id) }
            } else {
                readerOpening = OperationalDiagnostics.shared.begin("open_reader_to_first_page", screen: "work_detail")
                readingChapter = ch
            }
        } label: {
            HStack(spacing: 10) {
                if selecting {
                    Image(systemName: selected.contains(ch.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected.contains(ch.id) ? Theme.accent : Theme.inkTertiary)
                }
                ChapterRowView(
                    title: flags.displayName(ch),
                    scanlator: chapterSubtitle(ch, pageInProgress: progress.pageInProgress(ch)),
                    isRead: isRead,
                    isBookmarked: isBookmarked,
                    onToggleRead: {
                        ChapterStore.setRead(!isRead, chapter: ch, mangaId: progressId, mangaTitle: model.displayTitle, context: modelContext)
                    },
                    onToggleBookmark: {
                        ChapterStore.setBookmarked(!isBookmarked, chapter: ch, mangaId: progressId, context: modelContext)
                    }
                )
                .download(DownloadManager.shared.state(of: ch, mangaId: progressId)) { toggleDownload(ch) }
            }
        }.diagnosticControl("work_chapter_row")
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(Theme.hairline)
        .listRowInsets(EdgeInsets(top: 0, leading: Theme.Space.margin, bottom: 0, trailing: Theme.Space.margin))
        .swipeActions(edge: .leading) { swipeButton(ChapterSwipeAction.leading, ch, isRead: isRead, isBookmarked: isBookmarked) }
        .swipeActions(edge: .trailing) { swipeButton(ChapterSwipeAction.trailing, ch, isRead: isRead, isBookmarked: isBookmarked) }
        .contextMenu {
            Button {
                OperationalDiagnostics.shared.activate("work_chapter_menu_read")
                ChapterStore.setRead(!isRead, chapter: ch, mangaId: progressId, mangaTitle: model.displayTitle, context: modelContext)
            } label: {
                Label(isRead ? "Marcar como não lido" : "Marcar como lido", systemImage: isRead ? "circle" : "checkmark.circle")
            }
            Button {
                OperationalDiagnostics.shared.activate("work_chapter_menu_previous_read")
                ChapterStore.markPreviousRead(before: ch, in: model.chapters, mangaId: progressId, mangaTitle: model.displayTitle, context: modelContext)
            } label: {
                Label("Marcar anteriores como lidos", systemImage: "text.badge.checkmark")
            }
            Button {
                OperationalDiagnostics.shared.activate("work_chapter_menu_bookmark")
                ChapterStore.setBookmarked(!isBookmarked, chapter: ch, mangaId: progressId, context: modelContext)
            } label: {
                Label(isBookmarked ? "Tirar marcador" : "Marcar", systemImage: isBookmarked ? "bookmark.slash" : "bookmark")
            }
            downloadMenuButton(ch)
        }
    }

    @ViewBuilder
    private func downloadMenuButton(_ ch: SourceChapterItem) -> some View {
        switch DownloadManager.shared.state(of: ch, mangaId: progressId) {
        case .downloaded:
            Button(role: .destructive) {
                OperationalDiagnostics.shared.activate("work_chapter_remove_download")
                toggleDownload(ch)
            } label: { Label("Apagar download", systemImage: "trash") }
            .diagnosticControl("work_chapter_remove_download")
        case .queued, .downloading:
            Button {
                OperationalDiagnostics.shared.activate("work_chapter_cancel_download")
                toggleDownload(ch)
            } label: { Label("Cancelar download", systemImage: "xmark.circle") }
            .diagnosticControl("work_chapter_cancel_download")
        case .none, .failed:
            Button {
                OperationalDiagnostics.shared.activate("work_chapter_download")
                toggleDownload(ch)
            } label: { Label("Baixar", systemImage: "arrow.down.circle") }
            .diagnosticControl("work_chapter_download")
        }
    }

    private func toggleDownload(_ chapter: SourceChapterItem) {
        model.toggleDownload(chapter, mangaId: progressId)
    }

    private func download(_ choice: WorkDetailViewModel.DownloadChoice) {
        model.download(choice, mangaId: progressId, progress: progress)
    }

    @ViewBuilder
    private func swipeButton(_ action: ChapterSwipeAction, _ ch: SourceChapterItem, isRead: Bool, isBookmarked: Bool) -> some View {
        switch action {
        case .toggleRead:
            Button {
                OperationalDiagnostics.shared.activate("work_chapter_swipe_read")
                ChapterStore.setRead(!isRead, chapter: ch, mangaId: progressId, mangaTitle: model.displayTitle, context: modelContext)
            } label: {
                Label(isRead ? "Não lido" : "Lido", systemImage: isRead ? "circle" : "checkmark.circle")
            }
            .tint(Theme.accent)
        case .toggleBookmark:
            Button {
                OperationalDiagnostics.shared.activate("work_chapter_swipe_bookmark")
                ChapterStore.setBookmarked(!isBookmarked, chapter: ch, mangaId: progressId, context: modelContext)
            } label: {
                Label("Marcador", systemImage: isBookmarked ? "bookmark.slash" : "bookmark")
            }
            .tint(Theme.caution)
        case .markPreviousRead:
            Button {
                OperationalDiagnostics.shared.activate("work_chapter_swipe_previous_read")
                ChapterStore.markPreviousRead(before: ch, in: model.chapters, mangaId: progressId, mangaTitle: model.displayTitle, context: modelContext)
            } label: {
                Label("Anteriores", systemImage: "text.badge.checkmark")
            }
            .tint(Theme.inkSecondary)
        case .download:
            let downloaded = DownloadManager.shared.state(of: ch, mangaId: progressId) != .none
            Button {
                OperationalDiagnostics.shared.activate("work_chapter_swipe_download")
                toggleDownload(ch)
            } label: {
                Label(downloaded ? "Apagar" : "Baixar", systemImage: downloaded ? "trash" : "arrow.down.circle")
            }
            .tint(downloaded ? Theme.critical : Theme.positive)
        case .disabled:
            EmptyView()
        }
    }

    private func applyToSelection(_ action: (SourceChapterItem) -> Void) {
        for chapter in model.chapters where selected.contains(chapter.id) { action(chapter) }
        selected = []
    }

    private func markSelection(read: Bool) {
        ChapterStore.setRead(read, chapters: model.chapters.filter { selected.contains($0.id) }, mangaId: progressId, mangaTitle: model.displayTitle, context: modelContext)
        selected = []
    }

    private func chapterSubtitle(_ ch: SourceChapterItem, pageInProgress: Int?) -> String {
        var parts: [String] = []
        if let pageInProgress { parts.append("Página \(pageInProgress)") }
        if let scan = ch.scanlator, !scan.isEmpty { parts.append(scan) }
        if model.work.refs.count > 1 { parts.append(SourceRouter.shared.sourceName(id: ch.sourceId)) }
        if let date = ch.uploadDate { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: " • ")
    }

    /// Primeiro capítulo não lido em ordem de leitura (lista está do mais novo para o mais antigo).
    private func nextChapterToRead(_ chapters: [SourceChapterItem], progress: ChapterProgress) -> SourceChapterItem? {
        // Um capítulo começado e não terminado vem antes.
        if let started = chapters.last(where: { progress.pageInProgress($0) != nil }) { return started }
        return chapters.last(where: { !progress.isRead($0) })
    }

    /// "Continuar" + "Cap. 12 · p. 3": curto para caber numa linha; o leitor de tela ouve o nome inteiro.
    private func continueLabel(_ chapter: SourceChapterItem, progress: ChapterProgress) -> (verb: String, detail: String, spoken: String) {
        let page = progress.pageInProgress(chapter)
        let verb = progress.hasAnyRead || page != nil ? "Continuar" : "Começar"
        let number = chapter.chapterNumber
        var detail = number >= 0 ? "Cap. \(Int(exactly: number).map(String.init) ?? String(format: "%g", number))" : flags.displayName(chapter)
        var spoken = "\(verb) \(flags.displayName(chapter))"
        if let page {
            detail += " · p. \(page)"
            spoken += ", página \(page)"
        }
        return (verb, detail, spoken)
    }

    private func missingTotal(_ chapters: [SourceChapterItem]) -> Int {
        let numbers = Array(Set(chapters.map(\.chapterNumber).filter { $0 > 0 }.map(floor))).sorted()
        return zip(numbers, numbers.dropFirst()).reduce(0) { $0 + ChapterGaps.missing(between: $1.0, and: $1.1) }
    }

    /// Fontes que pediram a verificação do Cloudflare: o usuário resolve na WebView.
    @ViewBuilder
    private var blockedBanner: some View {
        ForEach(model.blockedRefs, id: \.id) { ref in
            if let source = SourceRouter.shared.getSource(id: ref.sourceId), let url = URL(string: source.baseUrl) {
                Button {
                    OperationalDiagnostics.shared.activate("work_open_blocked_web")
                    webTarget = WebTarget(title: source.name, url: url)
                } label: {
                    HStack(spacing: Theme.Space.s) {
                        Image(systemName: "shield.lefthalf.filled")
                            .foregroundStyle(Theme.caution)
                        Text("\(source.name) pede verificação")
                            .foregroundStyle(Theme.ink)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .foregroundStyle(Theme.inkTertiary)
                    }
                    .font(.footnote)
                    .padding(Theme.Space.m)
                    .background(Theme.caution.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                }
                .diagnosticControl("work_open_blocked_web")
                .buttonStyle(.plain)
                .accessibilityHint("Abre o site para resolver a verificação anti-bot")
                .padding(.horizontal, Theme.Space.margin)
            }
        }
    }

    // MARK: - Biblioteca

    private func toggleFavorite() {
        if isFavorited {
            confirmRemoval = true
            return
        }
        if localManga == nil, let match = model.duplicate(context: modelContext) {
            duplicate = match
            return
        }
        addToLibrary()
    }

    private func addToLibrary() {
        if let manga = model.addToLibrary(existing: localManga, flags: localFlags, categories: categories, context: modelContext) {
            categoryTargets = [manga]
        }
    }
}

/// Busca aberta a partir de gênero, autor ou título.
struct SearchRequest: Hashable, Identifiable {
    let query: String
    var isTag = false
    var id: String { (isTag ? "tag:" : "") + query }
}
