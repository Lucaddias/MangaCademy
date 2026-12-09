import SwiftUI
import SwiftData
import UserNotifications
import UIKit

struct UpdatesView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(filter: #Predicate<Manga> { $0.isFavorite == true }) private var favorites: [Manga]
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]

    @State private var model = UpdatesViewModel()
    @State private var feedRevision = 0
    @AppStorage("updates_filter_unread") private var onlyUnread = false
    @AppStorage("updates_filter_downloaded") private var onlyDownloaded = false
    @State private var readerOpening: OperationalDiagnostics.Operation?
    @State private var readingTarget: LibraryReadingTarget?

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            let items = model.items(
                favorites: favorites,
                categories: categories,
                onlyUnread: onlyUnread,
                onlyDownloaded: onlyDownloaded
            )
            let days = Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.date) }
            List {
                Group {
                    if model.updater.isRunning {
                        Label {
                            Text("Verificando novidades…")
                        } icon: {
                            ProgressView()
                        }
                        .textRole(.meta)
                        .foregroundStyle(Theme.inkSecondary)
                    } else if !model.updater.errors.isEmpty {
                        NavigationLink {
                            UpdateErrorsView()
                        } label: {
                            Label("Algumas fontes não puderam ser verificadas", systemImage: "exclamationmark.triangle")
                                .textRole(.meta)
                                .foregroundStyle(Theme.caution)
                        }
                    } else if isUpToDate && !items.isEmpty {
                        Label("Você está em dia", systemImage: "checkmark.circle")
                            .textRole(.meta)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    if items.isEmpty && model.hasLoadedFeed && !model.updater.isRunning {
                        ContentUnavailableView(
                            isUpToDate ? "Você está em dia" : "Sem novidades para mostrar",
                            systemImage: isUpToDate ? "checkmark.circle" : "bell",
                            description: Text(emptyDescription)
                        )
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
            .refreshable {
                OperationalDiagnostics.shared.activate("updates_request_refresh")
                await model.updater.update(categoryId: model.categoryFilter, context: modelContext, recent: .scheduled)
            }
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
                        Toggle("Só não lidos", isOn: diagnosticBinding($onlyUnread, "updates_only_unread"))
                        Toggle("Só baixados", isOn: diagnosticBinding($onlyDownloaded, "updates_only_downloaded"))
                        if !categories.isEmpty {
                            Picker("Categoria", selection: diagnosticBinding($model.categoryFilter, "updates_category_filter")) {
                                Text("Todas").tag(String?.none)
                                Text("Padrão").tag(String?.some(""))
                                ForEach(categories) { Text($0.name).tag(String?.some($0.id)) }
                            }
                        }
                        Divider()
                        Button {
                            OperationalDiagnostics.shared.activate("updates_mark_all_read")
                            model.markAll(items, read: true, context: modelContext)
                        } label: { Label("Marcar todos como lidos", systemImage: "checkmark.circle") }
                    } label: {
                        Image(systemName: onlyUnread || onlyDownloaded || model.categoryFilter != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .fullScreenCover(item: $readingTarget) { target in
                ReaderView(mangaId: target.mangaId, mangaTitle: target.title, chapters: target.chapters, initialChapterIndex: target.index, coverUrl: target.coverUrl)
                    .environment(\.diagnosticReaderOpening, readerOpening)
            }
            .onAppear {
                AppNavigation.shared.updatesLastViewed = Date()
                UpdateNotifier.clearBadge()
            }
            .task {
                await model.prepare()
                await model.updater.checkRecentOnOpen(context: modelContext)
            }
            .task(id: feedRevision) {
                if model.hasLoadedFeed {
                    do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                }
                await model.reloadFeed(container: modelContext.container)
            }
            .onReceive(UpdatesFeed.changes) { feedRevision += 1 }
            .onReceive(NotificationCenter.default.publisher(for: .downloadsChanged).receive(on: RunLoop.main)) { _ in feedRevision += 1 }
            .diagnosticScreen("updates")
        }
    }

    private var isUpToDate: Bool {
        guard !favorites.isEmpty, model.updater.errors.isEmpty, let last = model.updater.lastRecentRun else { return false }
        return model.updater.lastRecentNewCount == 0 && Date().timeIntervalSince(last) < 3_600
    }

    private var emptyDescription: String {
        if favorites.isEmpty { return "Adicione obras à biblioteca para acompanhar seus capítulos." }
        if UpdateSettings.shared.intervalHours == 0 { return "A verificação automática está desligada nos Ajustes." }
        if let last = model.updater.lastRecentRun { return "Última verificação: \(last.formatted(.relative(presentation: .named)))." }
        return "Os capítulos aparecem aqui depois da verificação automática."
    }

    private func row(_ item: UpdateItem, continuesPrevious: Bool) -> some View {
        let work = UnifiedWork(libraryManga: item.manga)
        return Button {
            OperationalDiagnostics.shared.activate("updates_open_chapter")
            let operation = OperationalDiagnostics.shared.begin("open_reader_to_first_page", screen: "updates")
            readingTarget = model.readingTarget(for: item, context: modelContext)
            if readingTarget == nil { OperationalDiagnostics.shared.end(operation, .unavailable) }
            else { readerOpening = operation }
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
                if item.isDownloaded {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Theme.positive)
                        .accessibilityLabel("Baixado")
                }
            }
            .padding(.vertical, continuesPrevious ? Theme.Space.xs : Theme.Space.s)
            .opacity(item.isRead ? 0.45 : 1)
            .contentShape(Rectangle())
        }.diagnosticControl("updates_open_chapter")
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.manga.title), \(item.chapter.name)")
        .swipeActions(edge: .trailing) {
            Button {
                OperationalDiagnostics.shared.activate("updates_toggle_read")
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
        .hidesTabBar()
        .diagnosticScreen("upcoming")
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
        .hidesTabBar()
        .toolbar {
            Button("Tentar de novo") {
                OperationalDiagnostics.shared.activate("updates_retry_errors")
                Task { await updater.update(categoryId: nil, context: modelContext, recent: .retry) }
            }
            .diagnosticControl("updates_retry_errors")
            .disabled(updater.errors.isEmpty || updater.isRunning)
        }
        .diagnosticScreen("update_errors")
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
                Picker("Atualizar automaticamente", selection: diagnosticBinding($settings.intervalHours, "updates_interval_hours")) {
                    Text("Nunca").tag(0)
                    Text("A cada 12 horas").tag(12)
                    Text("Diariamente").tag(24)
                    Text("A cada 2 dias").tag(48)
                    Text("Semanalmente").tag(168)
                }
                .diagnosticControl("updates_interval_hours")
                Toggle("Só no Wi‑Fi", isOn: diagnosticBinding($settings.onlyOnWifi, "updates_only_on_wifi"))
                .diagnosticControl("updates_only_on_wifi")
                Toggle("Notificar capítulos novos", isOn: diagnosticBinding($settings.notify, "updates_notify"))
                .diagnosticControl("updates_notify")
                    .onChange(of: settings.notify) { _, on in
                        guard on else { return }
                        Task {
                            _ = await UpdateNotifier.ensurePermission()
                            await refreshNotificationStatus()
                        }
                    }
                if settings.notify && notificationStatus == .denied {
                    Button {
                        OperationalDiagnostics.shared.activate("updates_open_system_settings")
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Notificações bloqueadas — abrir Ajustes", systemImage: "exclamationmark.triangle")
                    }
                    .diagnosticControl("updates_open_system_settings")
                } else if settings.notify && notificationStatus == .notDetermined {
                    Button("Ativar notificações") {
                        OperationalDiagnostics.shared.activate("updates_enable_notifications")
                        Task {
                            _ = await UpdateNotifier.ensurePermission()
                            await refreshNotificationStatus()
                        }
                    }
                    .diagnosticControl("updates_enable_notifications")
                }
                Button {
                    OperationalDiagnostics.shared.activate("updates_request_refresh")
                    Task { await LibraryUpdater.shared.update(categoryId: nil, context: modelContext, recent: .scheduled) }
                } label: {
                    Label("Verificar novidades agora", systemImage: "arrow.clockwise")
                }
                .diagnosticControl("updates_request_refresh")
                .disabled(LibraryUpdater.shared.isRunning)
            } footer: {
                Text("Se o iOS atrasar, roda ao abrir o app. As notificações mostram os capítulos novos das obras da biblioteca.")
            }
            Section("Pular obras") {
                Toggle("Completas", isOn: diagnosticBinding($settings.skipCompleted, "updates_skip_completed"))
                .diagnosticControl("updates_skip_completed")
                Toggle("Não iniciadas", isOn: diagnosticBinding($settings.skipNotStarted, "updates_skip_not_started"))
                .diagnosticControl("updates_skip_not_started")
                Toggle("Com capítulos não lidos", isOn: diagnosticBinding($settings.skipWithUnread, "updates_skip_with_unread"))
                .diagnosticControl("updates_skip_with_unread")
                Toggle("Fora da previsão de lançamento", isOn: diagnosticBinding($settings.skipOutsidePrediction, "updates_skip_outside_prediction"))
                .diagnosticControl("updates_skip_outside_prediction")
            }
            Section {
                Toggle("Atualizar capa, sinopse e status", isOn: diagnosticBinding($settings.refreshMetadata, "updates_refresh_metadata"))
                .diagnosticControl("updates_refresh_metadata")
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
        .hidesTabBar()
        .task { await refreshNotificationStatus() }
        .diagnosticScreen("update_settings")
    }

    private func refreshNotificationStatus() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func categoryRow(_ name: String, id: String) -> some View {
        let state: TriState = settings.includedCategories.contains(id) ? .include : (settings.excludedCategories.contains(id) ? .exclude : .ignore)
        return Button {
            OperationalDiagnostics.shared.activate("update_category_state")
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
        }.diagnosticControl("update_category_state")
    }
}
