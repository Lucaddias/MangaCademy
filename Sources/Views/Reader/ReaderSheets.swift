import SwiftUI

struct ChapterDrawerSheet: View {
    let chapters: [SourceChapterItem]
    let currentIndex: Int
    let onSelectChapter: (Int) -> Void

    @State private var search = ""

    private var filtered: [(index: Int, chapter: SourceChapterItem)] {
        let indexed = chapters.enumerated().map { (index: $0.offset, chapter: $0.element) }
        if search.isEmpty { return indexed }
        return indexed.filter { $0.chapter.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(filtered, id: \.chapter.id) { item in
                    Button {
                        OperationalDiagnostics.shared.activate("reader_select_chapter")
                        onSelectChapter(item.index)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.chapter.name)
                                    .font(.subheadline)
                                    .fontWeight(item.index == currentIndex ? .bold : .regular)
                                    .foregroundStyle(item.index == currentIndex ? Color.blue : Color.primary)

                                if let scan = item.chapter.scanlator {
                                    Text(scan)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer()

                            if item.index == currentIndex {
                                Image(systemName: "checkmark")
                                    .font(.footnote.bold())
                                    .foregroundStyle(.blue)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .diagnosticControl("reader_select_chapter")
                }
                .listStyle(.plain)
                .onAppear {
                    if chapters.indices.contains(currentIndex) {
                        proxy.scrollTo(chapters[currentIndex].id, anchor: .center)
                    }
                }
            }
            .navigationTitle("Capítulos (\(chapters.count))")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Buscar capítulo...")
        }
        .diagnosticScreen("reader_chapters")
    }
}

// MARK: - Reader Preferences
enum ReaderPreferences {
    static func volumeButtonsFooter(inverted: Bool) -> String {
        let (forward, back) = inverted ? ("Volume +", "Volume −") : ("Volume −", "Volume +")
        return "\(forward) avança e \(back) volta. No fim do capítulo, o próximo é aberto em seguida. Enquanto ligado, os botões não mudam o volume dentro do leitor."
    }
}

// MARK: - Reader Settings Sheet
struct ReaderSettingsSheet: View {
    @Bindable var settings: ReaderSettings
    @Binding var modeOverride: ReadingMode?
    @Binding var orientationOverride: ReaderOrientation?
    let canSavePerManga: Bool
    let onClose: () -> Void

    @AppStorage(Preferences.Key.readerVolumeButtons) private var volumeButtons = Preferences.Default.readerVolumeButtons
    @AppStorage(Preferences.Key.readerInvertVolumeButtons) private var invertVolumeButtons = Preferences.Default.readerInvertVolumeButtons
    @AppStorage(Preferences.Key.incognito) private var incognito = Preferences.Default.incognito

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Nesta obra", selection: diagnosticBinding($modeOverride, "reader_sheets_mode_override")) {
                        Text("Padrão (\(settings.defaultMode.shortTitle))").tag(ReadingMode?.none)
                        ForEach(ReadingMode.allCases) { mode in
                            Text(mode.title).tag(ReadingMode?.some(mode))
                        }
                    }
                    .diagnosticControl("reader_sheets_mode_override")
                    Picker("Padrão", selection: diagnosticBinding($settings.defaultMode, "reader_sheets_default_mode")) {
                        ForEach(ReadingMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .diagnosticControl("reader_sheets_default_mode")
                } header: {
                    Text("Modo de leitura")
                } footer: {
                    if !canSavePerManga {
                        Text("O modo desta obra só fica salvo para obras da biblioteca.")
                    }
                }

                Section("Toque") {
                    Picker("Zonas de toque", selection: diagnosticBinding($settings.tapZones, "reader_sheets_tap_zones")) {
                        ForEach(TapZoneLayout.allCases) { Text($0.title).tag($0) }
                    }
                    .diagnosticControl("reader_sheets_tap_zones")
                    Picker("Inverter zonas", selection: diagnosticBinding($settings.tapInversion, "reader_sheets_tap_inversion")) {
                        ForEach(TapInversion.allCases) { Text($0.title).tag($0) }
                    }
                    .diagnosticControl("reader_sheets_tap_inversion")
                }

                Section("Paginado") {
                    Picker("Escala", selection: diagnosticBinding($settings.pageScale, "reader_sheets_page_scale")) {
                        ForEach(PageScale.allCases) { Text($0.title).tag($0) }
                    }
                    .diagnosticControl("reader_sheets_page_scale")
                    Picker("Posição inicial do zoom", selection: diagnosticBinding($settings.zoomStart, "reader_sheets_zoom_start")) {
                        ForEach(ZoomStart.allCases) { Text($0.title).tag($0) }
                    }
                    .diagnosticControl("reader_sheets_zoom_start")
                    Toggle("Duas páginas na horizontal", isOn: diagnosticBinding($settings.dualPageInLandscape, "reader_sheets_dual_page_in_landscape"))
                    .diagnosticControl("reader_sheets_dual_page_in_landscape")
                    Toggle("Girar páginas largas no retrato", isOn: diagnosticBinding($settings.rotateWidePages, "reader_sheets_rotate_wide_pages"))
                    .diagnosticControl("reader_sheets_rotate_wide_pages")
                }

                Section("Webtoon") {
                    VStack(alignment: .leading) {
                        Text("Margem lateral: \(Int(settings.webtoonSidePadding))%")
                        Slider(value: diagnosticBinding($settings.webtoonSidePadding, "reader_sheets_webtoon_side_padding"), in: 0...25, step: 5)
                        .diagnosticControl("reader_sheets_webtoon_side_padding")
                    }
                }

                Section("Geral") {
                    Toggle("Cortar bordas", isOn: diagnosticBinding($settings.cropBorders, "reader_sheets_crop_borders"))
                    .diagnosticControl("reader_sheets_crop_borders")
                    Picker("Fundo", selection: diagnosticBinding($settings.background, "reader_sheets_background")) {
                        ForEach(ReaderBackground.allCases) { Text($0.title).tag($0) }
                    }
                    .diagnosticControl("reader_sheets_background")
                    Toggle("Mostrar número da página", isOn: diagnosticBinding($settings.showPageNumber, "reader_sheets_show_page_number"))
                    .diagnosticControl("reader_sheets_show_page_number")
                    Toggle("Manter tela ligada", isOn: diagnosticBinding($settings.keepScreenOn, "reader_sheets_keep_screen_on"))
                    .diagnosticControl("reader_sheets_keep_screen_on")
                    Picker("Orientação nesta obra", selection: diagnosticBinding($orientationOverride, "reader_sheets_orientation_override")) {
                        Text("Padrão (\(settings.defaultOrientation.title))").tag(ReaderOrientation?.none)
                        ForEach(ReaderOrientation.allCases) { Text($0.title).tag(ReaderOrientation?.some($0)) }
                    }
                    .diagnosticControl("reader_sheets_orientation_override")
                    Picker("Orientação padrão", selection: diagnosticBinding($settings.defaultOrientation, "reader_sheets_default_orientation")) {
                        ForEach(ReaderOrientation.allCases) { Text($0.title).tag($0) }
                    }
                    .diagnosticControl("reader_sheets_default_orientation")
                    Toggle("Sempre mostrar transição de capítulo", isOn: diagnosticBinding($settings.alwaysShowTransition, "reader_sheets_always_show_transition"))
                    .diagnosticControl("reader_sheets_always_show_transition")
                }

                Section("Cores") {
                    VStack(alignment: .leading) {
                        Text("Escurecer: \(Int(settings.dimming * 100))%")
                        Slider(value: diagnosticBinding($settings.dimming, "reader_sheets_dimming"), in: 0...0.8)
                        .diagnosticControl("reader_sheets_dimming")
                    }
                    Toggle("Escala de cinza", isOn: diagnosticBinding($settings.grayscale, "reader_sheets_grayscale"))
                    .diagnosticControl("reader_sheets_grayscale")
                    Toggle("Inverter cores", isOn: diagnosticBinding($settings.invertColors, "reader_sheets_invert_colors"))
                    .diagnosticControl("reader_sheets_invert_colors")
                    Toggle("Filtro de cor", isOn: diagnosticBinding($settings.colorFilterEnabled, "reader_sheets_color_filter_enabled"))
                    .diagnosticControl("reader_sheets_color_filter_enabled")
                    if settings.colorFilterEnabled {
                        ColorPicker("Cor do filtro", selection: diagnosticBinding($settings.colorFilterColor, "reader_sheets_color_filter_color"), supportsOpacity: false)
                        .diagnosticControl("reader_sheets_color_filter_color")
                        Picker("Mistura", selection: diagnosticBinding($settings.colorFilterBlend, "reader_sheets_color_filter_blend")) {
                            ForEach(ColorFilterBlend.allCases) { Text($0.title).tag($0) }
                        }
                        .diagnosticControl("reader_sheets_color_filter_blend")
                    }
                }

                Section("Capítulos") {
                    Toggle("Pular capítulos lidos", isOn: diagnosticBinding($settings.skipRead, "reader_sheets_skip_read"))
                    .diagnosticControl("reader_sheets_skip_read")
                    Toggle("Pular capítulos repetidos", isOn: diagnosticBinding($settings.skipDuplicates, "reader_sheets_skip_duplicates"))
                    .diagnosticControl("reader_sheets_skip_duplicates")
                    Stepper("Pré-carregar \(settings.preloadCount) páginas", value: diagnosticBinding($settings.preloadCount, "reader_sheets_preload_count"), in: 0...10)
                    .diagnosticControl("reader_sheets_preload_count")
                    Toggle("Pré-carregar só no Wi‑Fi", isOn: diagnosticBinding($settings.preloadOnlyOnWifi, "reader_sheets_preload_only_on_wifi"))
                    .diagnosticControl("reader_sheets_preload_only_on_wifi")
                }

                Section {
                    Picker("Economia de dados", selection: diagnosticBinding($settings.dataSaver, "reader_sheets_data_saver")) {
                        ForEach(DataSaverMode.allCases) { Text($0.title).tag($0) }
                    }
                    .diagnosticControl("reader_sheets_data_saver")
                } footer: {
                    Text("Usa imagens mais leves quando a fonte oferece (MangaDex) e pré-carrega menos páginas. Vale a partir do próximo capítulo aberto.")
                }

                Section {
                    Toggle("Modo anônimo", isOn: $incognito)
                } footer: {
                    Text("Enquanto ligado, nada vai para o histórico e o progresso não é salvo.")
                }

                Section {
                    Toggle("Virar página com o volume", isOn: diagnosticBinding($volumeButtons, "reader_sheets_volume_buttons"))
                    .diagnosticControl("reader_sheets_volume_buttons")
                    Toggle("Inverter botões", isOn: diagnosticBinding($invertVolumeButtons, "reader_sheets_invert_volume_buttons"))
                    .diagnosticControl("reader_sheets_invert_volume_buttons")
                        .disabled(!volumeButtons)
                } header: {
                    Text("Botões de Volume")
                } footer: {
                    Text(ReaderPreferences.volumeButtonsFooter(inverted: invertVolumeButtons))
                }
            }
            .navigationTitle("Ajustes do Leitor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Pronto", action: diagnosticAction("reader_settings_done", onClose))
                        .diagnosticControl("reader_settings_done")
                }
            }
        }
        .diagnosticScreen("reader_settings")
    }
}

// MARK: - Chapter Info Sheet
struct ChapterInfoSheet: View {
    let mangaTitle: String
    let chapter: SourceChapterItem?
    let totalPages: Int
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section(header: Text("Informações")) {
                    LabeledContent("Obra", value: mangaTitle)
                    LabeledContent("Capítulo", value: chapter?.name ?? "-")
                    if let scan = chapter?.scanlator, !scan.isEmpty {
                        LabeledContent("Scanlator", value: scan)
                    }
                    if let chapter {
                        LabeledContent("Fonte", value: SourceRouter.shared.sourceName(id: chapter.sourceId))
                    }
                    LabeledContent("Páginas", value: "\(totalPages)")
                }
            }
            .navigationTitle("Detalhes do Capítulo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fechar", action: diagnosticAction("reader_info_close", onClose))
                        .diagnosticControl("reader_info_close")
                }
            }
        }
        .diagnosticScreen("reader_chapter_info")
    }
}

// MARK: - Avisos
