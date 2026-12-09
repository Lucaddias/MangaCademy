import SwiftUI
import SwiftData

public struct SettingsView: View {
    @State private var cacheCleared = false
    @State private var router = SourceRouter.shared
    @State private var readerSettings = ReaderSettings.shared
    @State private var librarySettings = LibrarySettings.shared
    @State private var downloads = DownloadManager.shared
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]
    @AppStorage("chapter_swipe_start") private var swipeStart = ChapterSwipeAction.toggleBookmark.rawValue
    @AppStorage("chapter_swipe_end") private var swipeEnd = ChapterSwipeAction.toggleRead.rawValue
    @AppStorage(Preferences.Key.languageFilter) private var filterRaw: String = Preferences.Default.languageFilter.rawValue
    @AppStorage(Preferences.Key.readerVolumeButtons) private var volumeButtons = Preferences.Default.readerVolumeButtons
    @AppStorage(Preferences.Key.readerInvertVolumeButtons) private var invertVolumeButtons = Preferences.Default.readerInvertVolumeButtons

    public init() {}

    /// "1.0.0 (1)", lido do Info.plist do app.
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    public var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        NavigationLink {
                            SourcesCatalogView()
                        } label: {
                            LabeledContent("Catálogo de fontes") {
                                Text("\(router.totalSourceCount)")
                                    .monospacedDigit()
                            }
                        }
                        .accessibilityValue("\(router.totalSourceCount) fontes integradas")

                        // Antes era a aba "Fontes" do Explorar
                        NavigationLink("Fontes") {
                            SourcesListView()
                                .navigationTitle("Fontes")
                                .navigationBarTitleDisplayMode(.inline)
                        }

                        Picker("Idioma preferido", selection: diagnosticBinding($filterRaw, "settings_filter_raw")) {
                            ForEach(LanguageFilter.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .diagnosticControl("settings_filter_raw")

                        Button {
                            OperationalDiagnostics.shared.activate("settings_refresh_sources")
                            Task { await router.probeNativeSources() }
                        } label: {
                            HStack {
                                Text("Verificar fontes nativas")
                                Spacer()
                                if router.isProbing {
                                    ProgressView()
                                } else if let updated = router.lastHealthCheck {
                                    Text(updated.formatted(.relative(presentation: .named)))
                                        .foregroundStyle(Theme.inkTertiary)
                                }
                            }
                        }
                        .diagnosticControl("settings_refresh_sources")
                        .disabled(router.isProbing)

                        if router.unhealthySourceCount > 0 {
                            Button("Limpar falhas temporárias (\(router.unhealthySourceCount))") {
                                router.resetAllHealth()
                            }
                        }
                    } header: {
                        Text("Fontes")
                    }

                    Section("Biblioteca") {
                        NavigationLink("Categorias (\(categories.count))") { CategoryManagerView() }
                        NavigationLink("Atualizações") { UpdateSettingsView() }
                        Picker("Categoria ao adicionar", selection: diagnosticBinding($librarySettings.defaultCategory, "settings_default_category")) {
                            Text("Padrão").tag("")
                            Text("Perguntar sempre").tag("ask")
                            ForEach(categories) { Text($0.name).tag($0.id) }
                        }
                        .diagnosticControl("settings_default_category")
                        Picker("Deslizar para a direita", selection: diagnosticBinding($swipeStart, "settings_swipe_start")) {
                            ForEach(ChapterSwipeAction.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .diagnosticControl("settings_swipe_start")
                        Picker("Deslizar para a esquerda", selection: diagnosticBinding($swipeEnd, "settings_swipe_end")) {
                            ForEach(ChapterSwipeAction.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .diagnosticControl("settings_swipe_end")
                    }

                    Section {
                        Picker("Modo de leitura padrão", selection: diagnosticBinding($readerSettings.defaultMode, "settings_default_mode")) {
                            ForEach(ReadingMode.allCases) { Text($0.title).tag($0) }
                        }
                        .diagnosticControl("settings_default_mode")
                        Toggle("Virar página com o volume", isOn: diagnosticBinding($volumeButtons, "settings_volume_buttons"))
                        .diagnosticControl("settings_volume_buttons")
                        Toggle("Inverter botões de volume", isOn: diagnosticBinding($invertVolumeButtons, "settings_invert_volume_buttons"))
                        .diagnosticControl("settings_invert_volume_buttons")
                            .disabled(!volumeButtons)
                    } header: {
                        Text("Leitor")
                    }

                    Section("Downloads") {
                        NavigationLink {
                            DownloadQueueView()
                        } label: {
                            LabeledContent("Fila de downloads", value: downloads.queue.isEmpty ? "" : "\(downloads.queue.count)")
                        }
                        NavigationLink("Ajustes de download") { DownloadSettingsView() }
                    }

                    Section("Dados") {
                        NavigationLink("Estatísticas") { StatsView() }
                        NavigationLink("Conta do catálogo") { CatalogConnectionSettingsView() }
                        NavigationLink("Backup e restauração") { BackupView() }
                        NavigationLink("Aparência e segurança") { SecurityAppearanceView() }
                        NavigationLink("Limpeza e avançado") { DataCleanupView() }
                        Button {
                            OperationalDiagnostics.shared.activate("settings_clear_cache")
                            ImageCache.shared.clearCache()
                            MetadataCache.shared.clear()
                            cacheCleared = true
                        } label: {
                            HStack {
                                Text("Limpar cache de imagens")
                                    .foregroundStyle(Theme.critical)
                                Spacer()
                                if cacheCleared {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Theme.positive)
                                }
                            }
                        }
                        .diagnosticControl("settings_clear_cache")
                    }

                    OperationalDiagnosticsSettings()

                    Section("Sobre") {
                        LabeledContent("Versão", value: appVersion)
                        LabeledContent("Roteador de fontes", value: "Catálogo próprio (\(router.totalSourceCount))")
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .themedList()
            .navigationTitle("Ajustes")
            .navigationDestination(for: SourceRoute.self) { route in
                if let source = SourceRouter.shared.getSource(id: route.id) {
                    SourceBrowseView(source: source)
                }
            }
            .navigationDestination(for: UnifiedWork.self) { work in
                MangaDetailView(work: work)
            }
            .diagnosticScreen("settings")
        }
    }
}
