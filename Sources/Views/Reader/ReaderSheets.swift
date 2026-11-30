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
                    Picker("Nesta obra", selection: $modeOverride) {
                        Text("Padrão (\(settings.defaultMode.shortTitle))").tag(ReadingMode?.none)
                        ForEach(ReadingMode.allCases) { mode in
                            Text(mode.title).tag(ReadingMode?.some(mode))
                        }
                    }
                    Picker("Padrão", selection: $settings.defaultMode) {
                        ForEach(ReadingMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } header: {
                    Text("Modo de leitura")
                } footer: {
                    if !canSavePerManga {
                        Text("O modo desta obra só fica salvo para obras da biblioteca.")
                    }
                }

                Section("Toque") {
                    Picker("Zonas de toque", selection: $settings.tapZones) {
                        ForEach(TapZoneLayout.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Inverter zonas", selection: $settings.tapInversion) {
                        ForEach(TapInversion.allCases) { Text($0.title).tag($0) }
                    }
                }

                Section("Paginado") {
                    Picker("Escala", selection: $settings.pageScale) {
                        ForEach(PageScale.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Posição inicial do zoom", selection: $settings.zoomStart) {
                        ForEach(ZoomStart.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Duas páginas na horizontal", isOn: $settings.dualPageInLandscape)
                    Toggle("Girar páginas largas no retrato", isOn: $settings.rotateWidePages)
                }

                Section("Webtoon") {
                    VStack(alignment: .leading) {
                        Text("Margem lateral: \(Int(settings.webtoonSidePadding))%")
                        Slider(value: $settings.webtoonSidePadding, in: 0...25, step: 5)
                    }
                }

                Section("Geral") {
                    Toggle("Cortar bordas", isOn: $settings.cropBorders)
                    Picker("Fundo", selection: $settings.background) {
                        ForEach(ReaderBackground.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Mostrar número da página", isOn: $settings.showPageNumber)
                    Toggle("Manter tela ligada", isOn: $settings.keepScreenOn)
                    Picker("Orientação nesta obra", selection: $orientationOverride) {
                        Text("Padrão (\(settings.defaultOrientation.title))").tag(ReaderOrientation?.none)
                        ForEach(ReaderOrientation.allCases) { Text($0.title).tag(ReaderOrientation?.some($0)) }
                    }
                    Picker("Orientação padrão", selection: $settings.defaultOrientation) {
                        ForEach(ReaderOrientation.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Sempre mostrar transição de capítulo", isOn: $settings.alwaysShowTransition)
                }

                Section("Cores") {
                    VStack(alignment: .leading) {
                        Text("Escurecer: \(Int(settings.dimming * 100))%")
                        Slider(value: $settings.dimming, in: 0...0.8)
                    }
                    Toggle("Escala de cinza", isOn: $settings.grayscale)
                    Toggle("Inverter cores", isOn: $settings.invertColors)
                    Toggle("Filtro de cor", isOn: $settings.colorFilterEnabled)
                    if settings.colorFilterEnabled {
                        ColorPicker("Cor do filtro", selection: $settings.colorFilterColor, supportsOpacity: false)
                        Picker("Mistura", selection: $settings.colorFilterBlend) {
                            ForEach(ColorFilterBlend.allCases) { Text($0.title).tag($0) }
                        }
                    }
                }

                Section("Capítulos") {
                    Toggle("Pular capítulos lidos", isOn: $settings.skipRead)
                    Toggle("Pular capítulos repetidos", isOn: $settings.skipDuplicates)
                    Stepper("Pré-carregar \(settings.preloadCount) páginas", value: $settings.preloadCount, in: 0...10)
                    Toggle("Pré-carregar só no Wi‑Fi", isOn: $settings.preloadOnlyOnWifi)
                }

                Section {
                    Toggle("Modo anônimo", isOn: $incognito)
                } footer: {
                    Text("Enquanto ligado, nada vai para o histórico e o progresso não é salvo.")
                }

                Section {
                    Toggle("Virar página com o volume", isOn: $volumeButtons)
                    Toggle("Inverter botões", isOn: $invertVolumeButtons)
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
                    Button("Pronto", action: onClose)
                }
            }
        }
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
                        LabeledContent("Fonte", value: SourceManager.shared.sourceName(id: chapter.sourceId))
                    }
                    LabeledContent("Páginas", value: "\(totalPages)")
                }
            }
            .navigationTitle("Detalhes do Capítulo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fechar", action: onClose)
                }
            }
        }
    }
}

// MARK: - Avisos
