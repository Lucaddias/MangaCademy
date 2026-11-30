import SwiftUI
import SwiftData
import UserNotifications
import UIKit

struct UpdatesView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var records: [Chapter]
    @Query(filter: #Predicate<Manga> { $0.isFavorite == true }) private var favorites: [Manga]
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]

    @State private var model = UpdatesViewModel()
    @AppStorage("updates_filter_unread") private var onlyUnread = false
    @AppStorage("updates_filter_downloaded") private var onlyDownloaded = false
    @State private var readingTarget: LibraryReadingTarget?

    init() {
        // Últimos 90 dias de capítulos novos.
        let cutoff = Date().addingTimeInterval(-90 * 86_400)
        _records = Query(
            filter: #Predicate<Chapter> { $0.dateFetch.flatMap { $0 > cutoff } == true },
            sort: \Chapter.dateFetch,
            order: .reverse
        )
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            let items = model.items(
                records: records,
                favorites: favorites,
                categories: categories,
                onlyUnread: onlyUnread,
                onlyDownloaded: onlyDownloaded
            )
            let days = Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.date) }
            List {
                Group {
                    if model.updater.isRunning {
                        UpdateProgressBar(updater: model.updater)
                            .listRowInsets(EdgeInsets())
                            .padding(.vertical, Theme.Space.s)
                    }
                    if !model.updater.errors.isEmpty {
                        NavigationLink {
                            UpdateErrorsView()
                        } label: {
                            Label("\(model.updater.errors.count) falhas", systemImage: "exclamationmark.triangle")
                                .textRole(.meta)
                                .foregroundStyle(Theme.caution)
                        }
                        .accessibilityLabel("\(model.updater.errors.count) obras falharam na última atualização")
                    }
                    if items.isEmpty && !model.updater.isRunning {
                        ContentUnavailableView {
                            Label("Sem novidades", systemImage: "bell")
                        } description: {
                            Text(lastRunText)
                        } actions: {
                            Button("Atualizar") { Task { await model.runUpdate(context: modelContext) } }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                ForEach(days.keys.sorted(by: >), id: \.self) { day in
                    let dayItems = days[day] ?? []
                    Section {
                        ForEach(Array(dayItems.enumerated()), id: \.element.id) { offset, item in
                            // Capítulos seguidos da mesma obra: capa e título só no primeiro
                            row(item, continuesPrevious: offset > 0 && dayItems[offset - 1].manga.id == item.manga.id)
                        }
                    } header: {
                        Text(day.formatted(.relative(presentation: .named, unitsStyle: .wide)).capitalized(with: .current))
                            .textRole(.caption)
                            .fontWeight(.semibold)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: Theme.Space.margin, bottom: 0, trailing: Theme.Space.margin))
                }
            }
            .listStyle(.plain)
            .themedList()
            .navigationTitle("Novidades")
            .refreshable { await model.updater.update(categoryId: nil, context: modelContext) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        UpcomingView()
                    } label: {
                        Image(systemName: "calendar")
                    }
                    .accessibilityLabel("Próximos lançamentos")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Toggle("Só não lidos", isOn: $onlyUnread)
                        Toggle("Só baixados", isOn: $onlyDownloaded)
                        if !categories.isEmpty {
                            Picker("Categoria", selection: $model.categoryFilter) {
                                Text("Todas").tag(String?.none)
                                Text("Padrão").tag(String?.some(""))
                                ForEach(categories) { Text($0.name).tag(String?.some($0.id)) }
                            }
                        }
                        Divider()
                        Button { model.markAll(items, read: true, context: modelContext) } label: { Label("Marcar todos como lidos", systemImage: "checkmark.circle") }
                    } label: {
                        Image(systemName: onlyUnread || onlyDownloaded || model.categoryFilter != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await model.runUpdate(context: modelContext) } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(model.updater.isRunning)
                        .accessibilityLabel("Atualizar biblioteca")
                }
            }
            .fullScreenCover(item: $readingTarget) { target in
                ReaderView(mangaId: target.mangaId, mangaTitle: target.title, chapters: target.chapters, initialChapterIndex: target.index, coverUrl: target.coverUrl)
            }
            .onAppear {
                AppNavigation.shared.updatesLastViewed = Date()
                UpdateNotifier.clearBadge()
            }
            .task { await model.prepare(context: modelContext) }
            .onReceive(NotificationCenter.default.publisher(for: .downloadsChanged)) { _ in model.downloadsChanged() }
        }
    }

    private var lastRunText: String {
        guard let last = model.updater.lastRun else { return "Puxe para atualizar." }
        return "Atualizado \(last.formatted(.relative(presentation: .named)))."
    }

    private func row(_ item: UpdateItem, continuesPrevious: Bool) -> some View {
        let work = UnifiedWork(libraryManga: item.manga)
        return Button {
            readingTarget = model.readingTarget(for: item, context: modelContext)
        } label: {
            HStack(spacing: Theme.Space.m) {
                Group {
                    if continuesPrevious {
                        Color.clear
                    } else {
                        AsyncMangaCover(urlString: work.coverUrl, cornerRadius: Theme.Radius.thumb, referer: work.coverSourceId.flatMap { SourceManager.shared.getSource(id: $0)?.imageReferer })
                    }
                }
                .frame(width: 40, height: continuesPrevious ? 0 : 60)
                VStack(alignment: .leading, spacing: 2) {
                    if !continuesPrevious {
                        Text(item.manga.title)
                            .textRole(.bodyStrong)
                            .lineLimit(1)
                    }
                    Text(item.chapter.name)
                        .textRole(.meta)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if DownloadStore.shared.isDownloaded(item.chapter, mangaId: item.manga.id) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Theme.positive)
                        .accessibilityLabel("Baixado")
                }
            }
            .padding(.vertical, continuesPrevious ? Theme.Space.xs : Theme.Space.s)
            .opacity(item.isRead ? 0.45 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.manga.title), \(item.chapter.name)")
        .swipeActions(edge: .trailing) {
            Button {
                ChapterStore.setRead(!item.isRead, chapter: item.chapter, mangaId: item.manga.id, context: modelContext)
            } label: {
                Label(item.isRead ? "Não lido" : "Lido", systemImage: item.isRead ? "circle" : "checkmark.circle")
            }
            .tint(Theme.accent)
        }
    }

}

/// Próximos lançamentos previstos (intervalo mediano entre capítulos de cada obra).
struct UpcomingView: View {
    @Query(filter: #Predicate<Manga> { $0.isFavorite == true && $0.nextUpdateAt != nil }, sort: \Manga.nextUpdateAt)
    private var mangas: [Manga]

    var body: some View {
        let days = Dictionary(grouping: mangas) { Calendar.current.startOfDay(for: $0.nextUpdateAt ?? Date()) }
        List {
            if mangas.isEmpty {
                ContentUnavailableView(
                    "Sem previsões",
                    systemImage: "calendar",
                    description: Text("A previsão aparece depois que a obra tem alguns capítulos com data de lançamento.")
                )
            }
            ForEach(days.keys.sorted(), id: \.self) { day in
                Section(day.formatted(date: .complete, time: .omitted).capitalized(with: .current)) {
                    ForEach(days[day] ?? []) { manga in
                        NavigationLink {
                            MangaDetailView(work: UnifiedWork(libraryManga: manga))
                        } label: {
                            HStack(spacing: 12) {
                                AsyncMangaCover(urlString: UnifiedWork(libraryManga: manga).coverUrl, cornerRadius: Theme.Radius.thumb)
                                    .frame(width: 36, height: 54)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(manga.title).textRole(.body).lineLimit(2)
                                    if let latest = manga.latestUploadAt {
                                        Text("Último: \(latest.formatted(date: .abbreviated, time: .omitted))")
                                            .textRole(.caption)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .themedList()
        .navigationTitle("Próximos")
    }
}

/// Obras que falharam na última atualização, com "tentar de novo".
struct UpdateErrorsView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var updater = LibraryUpdater.shared

    var body: some View {
        List {
            ForEach(updater.errors) { error in
                VStack(alignment: .leading, spacing: 4) {
                    Text(error.title).textRole(.bodyStrong)
                    Text(error.message).textRole(.meta)
                }
            }
        }
        .overlay {
            if updater.errors.isEmpty {
                ContentUnavailableView("Nenhum erro", systemImage: "checkmark.circle")
            }
        }
        .themedList()
        .navigationTitle("Erros da atualização")
        .toolbar {
            Button("Tentar de novo") {
                let ids = Set(updater.errors.map(\.mangaId))
                Task { await updater.update(categoryId: nil, context: modelContext, mangaIds: ids) }
            }
            .disabled(updater.errors.isEmpty || updater.isRunning)
        }
    }
}

/// Ajustes de atualização da biblioteca.
struct UpdateSettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var settings = UpdateSettings.shared
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("Atualizar automaticamente", selection: $settings.intervalHours) {
                    Text("Nunca").tag(0)
                    Text("A cada 12 horas").tag(12)
                    Text("Diariamente").tag(24)
                    Text("A cada 2 dias").tag(48)
                    Text("Semanalmente").tag(168)
                }
                Toggle("Só no Wi‑Fi", isOn: $settings.onlyOnWifi)
                Toggle("Notificar capítulos novos", isOn: $settings.notify)
                    .onChange(of: settings.notify) { _, on in
                        guard on else { return }
                        Task {
                            _ = await UpdateNotifier.ensurePermission()
                            await refreshNotificationStatus()
                        }
                    }
                if settings.notify && notificationStatus == .denied {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Notificações bloqueadas — abrir Ajustes", systemImage: "exclamationmark.triangle")
                    }
                } else if settings.notify && notificationStatus == .notDetermined {
                    Button("Ativar notificações") {
                        Task {
                            _ = await UpdateNotifier.ensurePermission()
                            await refreshNotificationStatus()
                        }
                    }
                }
                Button {
                    Task { await LibraryUpdater.shared.update(categoryId: nil, context: modelContext) }
                } label: {
                    Label("Verificar novidades agora", systemImage: "arrow.clockwise")
                }
                .disabled(LibraryUpdater.shared.isRunning)
            } footer: {
                Text("Se o iOS atrasar, roda ao abrir o app. As notificações mostram os capítulos novos das obras da biblioteca.")
            }
            Section("Pular obras") {
                Toggle("Completas", isOn: $settings.skipCompleted)
                Toggle("Não iniciadas", isOn: $settings.skipNotStarted)
                Toggle("Com capítulos não lidos", isOn: $settings.skipWithUnread)
                Toggle("Fora da previsão de lançamento", isOn: $settings.skipOutsidePrediction)
            }
            Section {
                Toggle("Atualizar capa, sinopse e status", isOn: $settings.refreshMetadata)
            }
            if !categories.isEmpty {
                Section {
                    categoryRow("Padrão", id: "")
                    ForEach(categories) { categoryRow($0.name, id: $0.id) }
                } header: {
                    Text("Categorias")
                } footer: {
                    Text("Toque para incluir ✓, excluir ✕ ou ignorar.")
                }
            }
        }
        .themedList()
        .navigationTitle("Atualizações")
        .task { await refreshNotificationStatus() }
    }

    private func refreshNotificationStatus() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func categoryRow(_ name: String, id: String) -> some View {
        let state: TriState = settings.includedCategories.contains(id) ? .include : (settings.excludedCategories.contains(id) ? .exclude : .ignore)
        return Button {
            settings.includedCategories.removeAll { $0 == id }
            settings.excludedCategories.removeAll { $0 == id }
            switch state.next {
            case .include: settings.includedCategories.append(id)
            case .exclude: settings.excludedCategories.append(id)
            case .ignore: break
            }
        } label: {
            HStack {
                Image(systemName: state.symbol)
                    .foregroundStyle(state == .exclude ? Theme.critical : Theme.accent)
                Text(name).foregroundStyle(Theme.ink)
            }
        }
    }
}
