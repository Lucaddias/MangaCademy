import SwiftUI
import SwiftData

/// Fila de downloads: progresso, pausar/retomar, reordenar e cancelar.
struct DownloadQueueView: View {
    @State private var manager = DownloadManager.shared

    var body: some View {
        List {
            if manager.waitingForWifi {
                Label("Aguardando Wi‑Fi (ajuste “Só no Wi‑Fi”).", systemImage: "wifi")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
            }
            if manager.queue.isEmpty {
                ContentUnavailableView("Nenhum download", systemImage: "arrow.down.circle", description: Text("Baixe capítulos pelo detalhe da obra."))
            }
            ForEach(manager.queue) { task in
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.mangaTitle).font(.caption).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                    Text(task.name).font(.subheadline).lineLimit(1)
                    switch task.state {
                    case .queued:
                        Text(manager.isPaused ? "Pausado" : "Na fila").font(.caption2).foregroundStyle(Theme.inkTertiary)
                    case .downloading:
                        ProgressView(value: task.fraction) {
                            Text(task.totalPages > 0 ? "\(task.downloadedPages) de \(task.totalPages) páginas" : "Buscando páginas…")
                                .font(.caption2)
                                .foregroundStyle(Theme.inkSecondary)
                        }
                    case .failed:
                        Text(task.error ?? "Falhou").font(.caption2).foregroundStyle(Theme.critical).lineLimit(2)
                    }
                }
                .swipeActions {
                    Button("Cancelar", role: .destructive) {
                        OperationalDiagnostics.shared.activate("downloads_cancel_item")
                        manager.cancel(task.id)
                    }
                }
            }
            .onMove { manager.move(fromOffsets: $0, toOffset: $1) }
        }
        .themedList()
        .navigationTitle("Fila de downloads")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !manager.queue.isEmpty {
                    Button(manager.isPaused ? "Retomar" : "Pausar", systemImage: manager.isPaused ? "play.fill" : "pause.fill") {
                        OperationalDiagnostics.shared.activate("downloads_toggle_pause")
                        if manager.isPaused { manager.resume() } else { manager.pause() }
                    }
                    .diagnosticControl("downloads_toggle_pause")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if manager.queue.contains(where: { $0.state == .failed }) {
                        Button("Tentar falhas de novo", systemImage: "arrow.clockwise") {
                            OperationalDiagnostics.shared.activate("downloads_retry_failed")
                            manager.retryFailed()
                        }
                    }
                    Button("Cancelar todos", systemImage: "xmark.circle", role: .destructive) {
                        OperationalDiagnostics.shared.activate("downloads_cancel_all")
                        manager.cancelAll()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .disabled(manager.queue.isEmpty)
            }
            ToolbarItem(placement: .topBarLeading) {
                if manager.queue.count > 1 { EditButton() }
            }
        }
        .diagnosticScreen("download_queue")
    }
}

/// Ajustes de download (como em Mais › Ajustes › Downloads no Mihon).
struct DownloadSettingsView: View {
    @State private var settings = DownloadSettings.shared
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]

    var body: some View {
        Form {
            Section {
                Toggle("Só no Wi‑Fi", isOn: diagnosticBinding($settings.onlyOnWifi, "downloads_only_on_wifi"))
                .diagnosticControl("downloads_only_on_wifi")
                Stepper("Fontes ao mesmo tempo: \(settings.parallelSources)", value: diagnosticBinding($settings.parallelSources, "downloads_parallel_sources"), in: 1...5)
                .diagnosticControl("downloads_parallel_sources")
                Stepper("Páginas ao mesmo tempo: \(settings.parallelPages)", value: diagnosticBinding($settings.parallelPages, "downloads_parallel_pages"), in: 1...10)
                .diagnosticControl("downloads_parallel_pages")
            }

            Section {
                Toggle("Somente baixados", isOn: diagnosticBinding($settings.downloadedOnly, "downloads_downloaded_only"))
                .diagnosticControl("downloads_downloaded_only")
            } footer: {
                Text("Biblioteca e Novidades mostram só obras e capítulos disponíveis offline.")
            }

            Section("Apagar") {
                Toggle("Depois de ler", isOn: diagnosticBinding($settings.deleteAfterRead, "downloads_delete_after_read"))
                .diagnosticControl("downloads_delete_after_read")
                if settings.deleteAfterRead {
                    Toggle("Manter capítulos marcados", isOn: diagnosticBinding($settings.keepBookmarked, "downloads_keep_bookmarked"))
                    .diagnosticControl("downloads_keep_bookmarked")
                }
                Toggle("Ao remover da biblioteca", isOn: diagnosticBinding($settings.deleteOnRemoveFromLibrary, "downloads_delete_on_remove_from_library"))
                .diagnosticControl("downloads_delete_on_remove_from_library")
            }

            Section {
                Toggle("Baixar capítulos novos", isOn: diagnosticBinding($settings.downloadNewChapters, "downloads_download_new_chapters"))
                .diagnosticControl("downloads_download_new_chapters")
                if settings.downloadNewChapters && !categories.isEmpty {
                    ForEach(categories) { category in
                        Toggle(category.name, isOn: diagnosticBinding(Binding(
                            get: { settings.newChapterCategories.contains(category.id) },
                            set: { on in
                                if on { settings.newChapterCategories.insert(category.id) } else { settings.newChapterCategories.remove(category.id) }
                            }
                        ), "downloads_category_enabled"))
                        .diagnosticControl("downloads_category_enabled")
                        .padding(.leading, 12)
                    }
                }
            } header: {
                Text("Automático")
            } footer: {
                Text(settings.downloadNewChapters && !categories.isEmpty
                     ? "Sem nenhuma categoria marcada, vale para a biblioteca toda."
                     : "Depois de cada atualização da biblioteca.")
            }

            Section {
                Picker("Baixar à frente", selection: diagnosticBinding($settings.downloadAhead, "downloads_download_ahead")) {
                    Text("Desligado").tag(0)
                    ForEach([2, 3, 5, 10], id: \.self) { Text("\($0) capítulos").tag($0) }
                }
                .diagnosticControl("downloads_download_ahead")
            } footer: {
                Text("Ao ler um capítulo baixado de uma obra da biblioteca, baixa os próximos não lidos.")
            }

            Section {
                NavigationLink("Armazenamento") { StorageView() }
            }
        }
        .themedList()
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .diagnosticScreen("download_settings")
    }
}

/// Espaço ocupado por obra, com opção de apagar; e os caches de capítulos e de capas.
struct StorageView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var rows: [Row] = []
    @State private var total: Int64 = 0
    @State private var cacheSize: Int64 = 0
    @State private var chapterCacheSize: Int64 = 0
    @State private var chapterCacheCount = 0
    @State private var confirmDeleteAll = false

    struct Row: Identifiable {
        let id: String
        let title: String
        let chapters: Int
        let size: Int64
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Downloads", value: format(total))
                LabeledContent("Cache de capítulos", value: "\(chapterCacheCount) capítulos · \(format(chapterCacheSize))")
                LabeledContent("Cache de capas", value: format(cacheSize))
                Button("Limpar cache de imagens") {
                    OperationalDiagnostics.shared.activate("storage_clear_cache")
                    ImageCache.shared.clearCache()
                    refresh()
                }
                .diagnosticControl("storage_clear_cache")
            } footer: {
                Text("O cache remove páginas temporárias conforme o progresso da leitura. Downloads permanecem no aparelho.")
            }
            if !rows.isEmpty {
                Section("Por obra") {
                    ForEach(rows) { row in
                        LabeledContent {
                            Text(format(row.size))
                        } label: {
                            Text(row.title).lineLimit(1)
                            Text("\(row.chapters) capítulos").font(.caption).foregroundStyle(Theme.inkSecondary)
                        }
                        .swipeActions {
                            Button("Apagar", role: .destructive) {
                                OperationalDiagnostics.shared.activate("storage_remove_work")
                                DownloadManager.shared.cancel(mangaId: row.id)
                                DownloadStore.shared.deleteManga(mangaId: row.id)
                                NotificationCenter.default.post(name: .downloadsChanged, object: nil)
                                refresh()
                            }
                        }
                    }
                }
                Section {
                    Button("Apagar todos os downloads", role: .destructive) {
                        OperationalDiagnostics.shared.activate("storage_prompt_clear_downloads")
                        confirmDeleteAll = true
                    }
                    .diagnosticControl("storage_prompt_clear_downloads")
                }
            }
        }
        .themedList()
        .navigationTitle("Armazenamento")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task { refresh() }
        .confirmationDialog("Apagar todos os capítulos baixados?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Apagar tudo", role: .destructive) {
                OperationalDiagnostics.shared.activate("storage_clear_downloads")
                DownloadManager.shared.cancelAll()
                DownloadStore.shared.deleteAll()
                NotificationCenter.default.post(name: .downloadsChanged, object: nil)
                refresh()
            }
        }
        .diagnosticScreen("download_storage")
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func refresh() {
        let store = DownloadStore.shared
        // Obras salvas e obras lidas fora da biblioteca (histórico) podem ter downloads.
        var titles: [String: String] = [:]
        for entry in (try? modelContext.fetch(FetchDescriptor<HistoryEntry>())) ?? [] { titles[entry.mangaId] = entry.mangaTitle }
        for manga in (try? modelContext.fetch(FetchDescriptor<Manga>())) ?? [] { titles[manga.id] = manga.title }
        rows = titles.compactMap { id, title in
            let count = store.downloadedCount(mangaId: id)
            guard count > 0 else { return nil }
            return Row(id: id, title: title, chapters: count, size: store.size(mangaId: id))
        }
        .sorted { $0.size > $1.size }
        total = store.totalSize
        cacheSize = ImageDiskStore.shared.coverSize
        chapterCacheSize = ChapterPageCache.shared.size
        chapterCacheCount = ChapterPageCache.shared.chapterCount
    }
}
