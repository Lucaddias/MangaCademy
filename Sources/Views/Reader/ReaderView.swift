import SwiftUI
import SwiftData

public struct ReaderView: View {
    @Environment(\.modelContext) private var modelContext

    let mangaId: String
    let mangaTitle: String
    let allChapters: [SourceChapterItem]
    let initialChapterIndex: Int
    let coverUrl: String?

    public init(
        mangaId: String,
        mangaTitle: String,
        chapters: [SourceChapterItem],
        initialChapterIndex: Int,
        coverUrl: String?
    ) {
        self.mangaId = mangaId
        self.mangaTitle = mangaTitle
        self.allChapters = chapters
        self.initialChapterIndex = initialChapterIndex
        self.coverUrl = coverUrl
    }

    public var body: some View {
        ReaderContentView(
            model: ReaderViewModel(
                mangaId: mangaId,
                mangaTitle: mangaTitle,
                chapters: allChapters,
                initialChapterIndex: initialChapterIndex,
                coverUrl: coverUrl,
                modelContext: modelContext
            )
        )
    }
}

private struct ReaderContentView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.diagnosticReaderOpening) private var openingFromParent
    @State private var firstVisiblePage: OperationalDiagnostics.Operation?
    @State private var diagnosticDisplayID: String?
    @State private var loadGeneration = 0
    @State var model: ReaderViewModel
    @State private var showControls = true
    // Webtoon
    @State private var webtoonScroller = ReaderScroller()
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var panX: CGFloat = 0
    @State private var panStart: CGFloat = 0

    // Botões de volume
    @AppStorage(Preferences.Key.readerVolumeButtons) private var volumeButtonsEnabled = Preferences.Default.readerVolumeButtons
    @AppStorage(Preferences.Key.readerInvertVolumeButtons) private var invertVolumeButtons = Preferences.Default.readerInvertVolumeButtons
    @State private var edgeHint: ReaderEdgeHint?
    @State private var toast: String?
    @State private var showTapZones = false

    // Sheets
    @State private var showChapterDrawer = false
    @State private var showSettingsSheet = false
    @State private var showInfoSheet = false

    // MARK: - Corpo

    var body: some View {
        @Bindable var model = model
        GeometryReader { proxy in
            ZStack {
                model.settings.background.color(colorScheme).ignoresSafeArea()

                if model.isLoading {
                    VStack(spacing: 16) {
                        ProgressView()
                        Text(model.currentChapter?.name ?? "Carregando capítulo...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if let error = model.errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.yellow)
                        Text(error)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Button("Tentar novamente") {
                            OperationalDiagnostics.shared.activate("reader_retry_chapter")
                            Task { await openChapter(model.startChapterIndex) }
                        }
                        .diagnosticControl("reader_retry_chapter")
                        .buttonStyle(.borderedProminent)
                        Button("Fechar") {
                            OperationalDiagnostics.shared.activate("reader_close_on_failure")
                            dismiss()
                        }
                        .diagnosticControl("reader_close_on_failure")
                    }
                } else {
                    content(size: proxy.size)
                        .modifier(ReaderColorFilters(settings: model.settings))
                }

                if showTapZones {
                    TapZoneOverlay(cells: model.settings.tapZones.cells(inversion: model.settings.tapInversion, mirrored: model.mode.isRightToLeft))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                if !showControls && model.settings.showPageNumber && !model.isLoading && model.errorMessage == nil, let segment = model.currentSegment {
                    VStack {
                        Spacer()
                        Text("\(model.currentPage) / \(segment.pages.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.45), in: Capsule())
                            .padding(.bottom, 6)
                    }
                    .allowsHitTesting(false)
                }

                if showControls && !model.isLoading && model.errorMessage == nil {
                    controls
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                if let message = edgeHint?.message ?? toast?.message {
                    VStack {
                        Spacer()
                        ReaderHintView(title: message.title, subtitle: message.subtitle)
                            .padding(.bottom, showControls ? 140 : 40)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .onAppear { model.isLandscape = proxy.size.width > proxy.size.height }
            .onChange(of: proxy.size) { _, size in model.isLandscape = size.width > size.height }
        }
        .statusBar(hidden: !showControls)
        .navigationBarHidden(true)
        .onVolumeButton(isEnabled: volumeButtonsEnabled && !isAnySheetPresented) { button in
            handleVolumeButton(button)
        }
        .task {
            model.beginSession()
            applyScreenSettings()
            await openChapter(model.startChapterIndex, opening: openingFromParent)
            if !model.settings.tapZonesExplained && model.settings.tapZones != .disabled {
                model.settings.tapZonesExplained = true
                flashTapZones()
            }
        }
        .onChange(of: model.position) { _, position in
            if firstVisiblePage != nil, let position { diagnosticDisplayID = position }
            model.positionChanged()
        }
        // Salva a página um instante depois de parar nela (e não a cada página que passa).
        .task(id: model.position) {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            model.saveProgress()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.resumeReadingTime()
            } else {
                if phase == .background { finishFirstPage(.abandoned) }
                model.saveProgress()
            }
        }
        .onChange(of: model.mode) { _, _ in resetZoom() }
        .onChange(of: model.orientation) { _, _ in applyScreenSettings() }
        .onChange(of: model.settings.keepScreenOn) { _, _ in applyScreenSettings() }
        .onChange(of: model.settings.tapZones) { _, _ in flashTapZones() }
        .onChange(of: model.settings.tapInversion) { _, _ in flashTapZones() }
        .onChange(of: model.currentChapterIndex, initial: true) { _, index in
            model.visitChapter(index)
        }
        .onDisappear {
            finishFirstPage(.abandoned)
            model.endSession()
            UIApplication.shared.isIdleTimerDisabled = false
            AppDelegate.lockOrientation(.all)
        }
        .task(id: edgeHint) {
            guard edgeHint != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { edgeHint = nil }
        }
        .task(id: toast) {
            guard toast != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { toast = nil }
        }
        .sheet(isPresented: $showChapterDrawer) {
            ChapterDrawerSheet(
                chapters: model.allChapters,
                currentIndex: model.currentChapterIndex,
                onSelectChapter: { index in
                    showChapterDrawer = false
                    hideControls()
                    Task { await openChapter(index) }
                }
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showSettingsSheet) {
            ReaderSettingsSheet(
                settings: model.settings,
                modeOverride: Binding(get: { model.modeOverride }, set: { model.setModeOverride($0) }),
                orientationOverride: Binding(get: { model.orientationOverride }, set: { model.setOrientationOverride($0) }),
                canSavePerManga: model.libraryManga != nil,
                onClose: { showSettingsSheet = false }
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showInfoSheet) {
            ChapterInfoSheet(
                mangaTitle: model.mangaTitle,
                chapter: model.currentChapter,
                totalPages: model.currentSegment?.pages.count ?? 0,
                onClose: { showInfoSheet = false }
            )
            .presentationDetents([.fraction(0.4)])
        }
        .diagnosticScreen("reader")
    }

    // MARK: - Conteúdo

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        if model.mode.isWebtoon {
            webtoon(size: size)
        } else {
            paged
        }
    }

    private func webtoon(size: CGSize) -> some View {
        @Bindable var model = model
        return ScrollView {
            LazyVStack(spacing: model.mode == .webtoonGaps ? 12 : 0) {
                ForEach(model.items) { item in
                    webtoonItem(item)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, size.width * model.settings.webtoonSidePadding / 100)
            .background(ScrollViewProbe(scroller: webtoonScroller))
        }
        .scrollPosition(id: $model.position)
        .scaleEffect(zoom)
        .offset(x: panX)
        .contentShape(Rectangle())
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in zoom = min(max(zoomBase * value.magnification, 1), 3) }
                .onEnded { _ in
                    zoomBase = zoom
                    clampPan(width: size.width)
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    guard zoom > 1 else { return }
                    panX = panStart + value.translation.width
                    clampPan(width: size.width)
                }
                .onEnded { _ in panStart = panX }
        )
        .onTapGesture(count: 2) {
            withAnimation(.easeInOut(duration: 0.25)) {
                if zoom > 1 { resetZoom() } else { zoom = 2; zoomBase = 2 }
            }
        }
        .onTapGesture(coordinateSpace: .local) { location in
            handleTap(CGPoint(x: location.x / max(size.width, 1), y: location.y / max(size.height, 1)))
        }
    }

    @ViewBuilder
    private func webtoonItem(_ item: ReaderItem) -> some View {
        switch item {
        case .page(_, let page, _):
            WebtoonPageView(page: page, cropBorders: model.settings.cropBorders, actions: pageActions,
                            onVisiblePage: pageAppearance(displayID: item.id))
        case .transition(let from, let to):
            transitionView(from: from, to: to)
                .frame(height: 320)
                .onAppear { model.reachedEnd(of: from) }
        case .previous(let chapter, let to):
            previousView(chapter: chapter, to: to)
                .frame(height: 220)
        }
    }

    @ViewBuilder
    private var paged: some View {
        @Bindable var model = model
        let displays = model.displayItems
        let stack = ForEach(displays) { display in
            pagedItem(display)
                .environment(\.layoutDirection, .leftToRight)
                .containerRelativeFrame([.horizontal, .vertical])
        }
        Group {
            if model.mode == .pagedVertical {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 0) { stack }
                        .scrollTargetLayout()
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) { stack }
                        .scrollTargetLayout()
                }
            }
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $model.position)
        .environment(\.layoutDirection, model.mode.isRightToLeft ? .rightToLeft : .leftToRight)
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func pagedItem(_ display: ReaderDisplayItem) -> some View {
        if display.items.count == 2 {
            let pages = display.items.compactMap(\.page)
            SpreadPageView(pages: model.mode.isRightToLeft ? pages.reversed() : pages,
                           cropBorders: model.settings.cropBorders, onTap: handleTap,
                           onVisiblePage: pageAppearance(displayID: display.id))
        } else {
            switch display.items[0] {
            case .page(_, let page, _):
                PagedPageView(
                    page: page,
                    scale: model.settings.pageScale,
                    zoomStart: model.settings.zoomStart,
                    cropBorders: model.settings.cropBorders,
                    rotateWide: model.settings.rotateWidePages,
                    rightToLeft: model.mode.isRightToLeft,
                    onTap: handleTap,
                    actions: pageActions,
                    onVisiblePage: pageAppearance(displayID: display.id)
                )
            case .transition(let from, let to):
                tappable(transitionView(from: from, to: to))
                    .onAppear { model.reachedEnd(of: from) }
            case .previous(let chapter, let to):
                tappable(previousView(chapter: chapter, to: to))
            }
        }
    }

    private func tappable(_ view: some View) -> some View {
        GeometryReader { proxy in
            view
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { location in
                    handleTap(CGPoint(x: location.x / max(proxy.size.width, 1), y: location.y / max(proxy.size.height, 1)))
                }
        }
    }

    private func transitionView(from: Int, to: Int?) -> some View {
        ChapterTransitionView(
            finished: model.allChapters[from].name,
            next: to.map { model.allChapters[$0].name },
            missing: model.missingChapters(from: from, to: to),
            isLoading: model.loadingNextIndex != nil && model.loadingNextIndex == to,
            error: model.segments.last?.chapterIndex == from ? model.nextLoadError : nil,
            onRetry: { model.appendNextChapter(force: true) },
            onClose: { dismiss() }
        )
    }

    private func previousView(chapter: Int, to: Int) -> some View {
        VStack(spacing: 10) {
            Text("Início de \(model.allChapters[chapter].name)")
                .font(.subheadline.bold())
            Text("Anterior: \(model.allChapters[to].name)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Abrir capítulo anterior") {
                OperationalDiagnostics.shared.activate("reader_open_previous")
                Task { await openChapter(to, atLastPage: true) }
            }
            .diagnosticControl("reader_open_previous")
            .buttonStyle(.bordered)
        }
        .foregroundStyle(model.settings.background == .white ? Color.black : Color.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pageActions: ReaderPageActions {
        ReaderPageActions(
            setAsCover: model.libraryManga == nil ? nil : { image in setCover(image) },
            onSaved: { message in showToast(message) }
        )
    }

    // MARK: - Controles

    private var controls: some View {
        VStack {
            HStack(spacing: 10) {
                Button {
                    OperationalDiagnostics.shared.activate("reader_close")
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(.ultraThinMaterial.opacity(0.8))
                        .clipShape(Circle())
                }
                .diagnosticControl("reader_close")

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.mangaTitle)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(model.currentChapter?.name ?? "")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }

                Spacer()

                if model.incognito {
                    Image(systemName: "eyeglasses")
                        .foregroundStyle(.white)
                        .accessibilityLabel("Modo anônimo")
                }

                Menu {
                    Picker("Modo de leitura", selection: diagnosticBinding(Binding(get: { model.mode }, set: { model.setModeOverride($0) }), "reader_modo_de_leitura")) {
                        ForEach(ReadingMode.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                } label: {
                    Text(model.mode.shortTitle)
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial.opacity(0.8))
                        .clipShape(Capsule())
                }
                .accessibilityLabel("Modo de leitura: \(model.mode.title)")
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .background(LinearGradient(colors: [.black.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom))

            Spacer()

            if let segment = model.currentSegment, segment.pages.count > 1 {
                pageSlider(segment)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
            }

            ReaderFloatingBar(
                hasPrevious: model.previousChapterIndex(before: model.currentChapterIndex) != nil,
                hasNext: model.nextChapterIndex(after: model.currentChapterIndex) != nil,
                onPrevious: {
                    guard let index = model.previousChapterIndex(before: model.currentChapterIndex) else { return }
                    hideControls()
                    Task { await openChapter(index) }
                },
                onNext: {
                    guard let index = model.nextChapterIndex(after: model.currentChapterIndex) else { return }
                    hideControls()
                    Task { await openChapter(index) }
                },
                onOpenChaptersList: { showChapterDrawer = true },
                onOpenSettings: { showSettingsSheet = true },
                onOpenComments: { showInfoSheet = true },
                onReportOrReload: { Task { await reloadCurrentChapter() } },
                onScrollToTop: {
                    if let id = model.displayId(page: 1, chapterIndex: model.currentChapterIndex) {
                        withAnimation(.easeInOut(duration: 0.4)) { model.position = id }
                    }
                    hideControls()
                }
            )
            .padding(.bottom, 16)
        }
    }

    /// Barra para pular de página. Fica aberta enquanto arrasta.
    private func pageSlider(_ segment: ReaderSegment) -> some View {
        let count = segment.pages.count
        let binding = Binding<Double>(
            get: { Double(min(max(model.currentPage, 1), count)) },
            set: { value in
                if let id = model.displayId(page: Int(value.rounded()), chapterIndex: segment.chapterIndex), id != model.position {
                    model.position = id
                }
            }
        )
        return HStack(spacing: 10) {
            Text("\(model.currentPage)")
                .frame(minWidth: 24)
            Slider(value: diagnosticBinding(binding, "reader_page_scrubber"), in: 1...Double(count), step: 1)
            .diagnosticControl("reader_page_scrubber")
                .tint(.white)
            Text("\(count)")
                .frame(minWidth: 24)
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(red: 0.13, green: 0.13, blue: 0.14).opacity(0.95), in: Capsule())
        .environment(\.layoutDirection, model.mode.isRightToLeft ? .rightToLeft : .leftToRight)
    }

    private var isAnySheetPresented: Bool {
        showChapterDrawer || showSettingsSheet || showInfoSheet
    }

    private func hideControls() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { showControls = false }
    }

    private func showToast(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) { toast = message }
    }

    private func flashTapZones() {
        guard model.settings.tapZones != .disabled else { return }
        withAnimation(.easeInOut(duration: 0.2)) { showTapZones = true }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(.easeInOut(duration: 0.3)) { showTapZones = false }
        }
    }

    // MARK: - Toques e botões

    private func handleTap(_ point: CGPoint) {
        if showControls {
            OperationalDiagnostics.shared.activate("reader_tap_hide_controls")
            hideControls()
            return
        }
        switch model.settings.tapZones.action(at: point, inversion: model.settings.tapInversion, mirrored: model.mode.isRightToLeft) {
        case .menu:
            OperationalDiagnostics.shared.activate("reader_tap_show_controls")
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { showControls = true }
        case .next:
            OperationalDiagnostics.shared.activate("reader_tap_next")
            turnPage(forward: true)
        case .previous:
            OperationalDiagnostics.shared.activate("reader_tap_previous")
            turnPage(forward: false)
        }
    }

    private func handleVolumeButton(_ button: VolumeButton) {
        guard !model.isLoading, model.errorMessage == nil, !model.segments.isEmpty else { return }
        // Por padrão o botão de baixo avança, como rolar a página para baixo.
        let forward = (button == .down) != invertVolumeButtons
        OperationalDiagnostics.shared.activate(forward ? "reader_volume_next" : "reader_volume_previous")
        guard showControls else {
            turnPage(forward: forward)
            return
        }
        hideControls()
        // Mudar o estado da tela atualiza a rolagem; vira só depois dessa atualização.
        DispatchQueue.main.async { turnPage(forward: forward) }
    }

    private func turnPage(forward: Bool) {
        if model.mode.isWebtoon {
            guard let moved = webtoonScroller.scroll(byScreens: forward ? 0.85 : -0.85) else { return }
            if !moved { reachedEdge(forward: forward) }
            return
        }
        let displays = model.displayItems
        guard let index = displays.firstIndex(where: { $0.id == model.currentDisplay?.id }) else { return }
        let target = index + (forward ? 1 : -1)
        guard displays.indices.contains(target) else {
            reachedEdge(forward: forward)
            return
        }
        withAnimation(.easeInOut(duration: 0.25)) { model.position = displays[target].id }
    }

    private func reachedEdge(forward: Bool) {
        let hint: ReaderEdgeHint
        if !forward {
            hint = .chapterStart
        } else if model.loadingNextIndex != nil {
            hint = .loadingNext
        } else if let last = model.segments.last, model.nextChapterIndex(after: last.chapterIndex) != nil {
            model.appendNextChapter(force: true)
            hint = .loadingNext
        } else {
            hint = .lastChapter
        }
        withAnimation(.easeInOut(duration: 0.2)) { edgeHint = hint }
    }

    private func resetZoom() {
        zoom = 1
        zoomBase = 1
        panX = 0
        panStart = 0
    }

    private func clampPan(width: CGFloat) {
        let limit = (zoom - 1) * width / 2
        panX = min(max(panX, -limit), limit)
        panStart = panX
    }

    private func openChapter(
        _ index: Int, atLastPage: Bool = false, opening: OperationalDiagnostics.Operation? = nil
    ) async {
        finishFirstPage(.abandoned)
        loadGeneration += 1
        let currentLoad = loadGeneration
        diagnosticDisplayID = nil
        firstVisiblePage = opening ?? OperationalDiagnostics.shared.begin("chapter_first_visible_page", screen: "reader")
        if model.allChapters.indices.contains(index) {
            edgeHint = nil
            resetZoom()
        }
        await model.openChapter(index, atLastPage: atLastPage)
        guard currentLoad == loadGeneration else { return }
        if Task.isCancelled { finishFirstPage(.abandoned) }
        else if model.errorMessage != nil { finishFirstPage(.failure) }
        else if firstVisiblePage != nil { diagnosticDisplayID = model.position }
    }

    private func pageAppearance(displayID: String) -> ((DiagnosticEvent.Result) -> Void)? {
        guard diagnosticDisplayID == displayID else { return nil }
        let currentLoad = loadGeneration
        return { result in
            guard currentLoad == loadGeneration, scenePhase == .active else { return }
            finishFirstPage(result)
        }
    }

    private func finishFirstPage(_ result: DiagnosticEvent.Result) {
        guard let operation = firstVisiblePage else { return }
        firstVisiblePage = nil
        OperationalDiagnostics.shared.end(operation, result)
    }

    private func reloadCurrentChapter() async {
        await model.clearCurrentChapterCache()
        await openChapter(model.currentChapterIndex)
        hideControls()
    }

    private func applyScreenSettings() {
        UIApplication.shared.isIdleTimerDisabled = model.settings.keepScreenOn
        AppDelegate.lockOrientation(model.orientation.mask)
    }

    private func setCover(_ image: UIImage) {
        guard let data = image.jpegData(compressionQuality: 0.9), model.setCover(data) else { return }
        showToast("Capa da obra atualizada")
    }
}

// MARK: - Filtros de cor

private struct ReaderColorFilters: ViewModifier {
    let settings: ReaderSettings

    func body(content: Content) -> some View {
        let filtered = content
            .grayscale(settings.grayscale ? 1 : 0)
            .overlay {
                if settings.colorFilterEnabled {
                    settings.colorFilterColor
                        .opacity(0.5)
                        .blendMode(settings.colorFilterBlend.blendMode)
                        .allowsHitTesting(false)
                        .ignoresSafeArea()
                }
            }
            .overlay {
                if settings.dimming > 0 {
                    Color.black.opacity(settings.dimming)
                        .allowsHitTesting(false)
                        .ignoresSafeArea()
                }
            }
        if settings.invertColors {
            filtered.colorInvert()
        } else {
            filtered
        }
    }
}

// MARK: - Transição entre capítulos

private struct ChapterTransitionView: View {
    let finished: String
    let next: String?
    let missing: Int
    let isLoading: Bool
    let error: String?
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("Fim de")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(finished)
                    .font(.headline)
            }
            Divider().frame(width: 120)
            if let next {
                VStack(spacing: 4) {
                    Text("Próximo")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(next)
                        .font(.headline)
                }
                if missing > 0 {
                    Label("\(missing) \(missing == 1 ? "capítulo faltando" : "capítulos faltando")", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.orange)
                }
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                    Button("Tentar novamente", action: diagnosticAction("reader_retry_next", onRetry))
                        .diagnosticControl("reader_retry_next")
                        .buttonStyle(.bordered)
                } else if isLoading {
                    ProgressView()
                }
            } else {
                Text("Não há próximo capítulo")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Fechar leitor", action: diagnosticAction("reader_close_at_transition", onClose))
                    .diagnosticControl("reader_close_at_transition")
                    .buttonStyle(.bordered)
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Color.black.opacity(0.85))
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Zonas de toque

private struct TapZoneOverlay: View {
    let cells: [[TapAction]]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { col in
                        let action = cells[row][col]
                        color(action)
                            .overlay {
                                Text(label(action))
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                            }
                    }
                }
            }
        }
        .ignoresSafeArea()
    }

    private func color(_ action: TapAction) -> Color {
        switch action {
        case .previous: return Color.blue.opacity(0.45)
        case .next: return Color.green.opacity(0.45)
        case .menu: return Color.gray.opacity(0.35)
        }
    }

    private func label(_ action: TapAction) -> String {
        switch action {
        case .previous: return "Anterior"
        case .next: return "Próxima"
        case .menu: return "Menu"
        }
    }
}

// MARK: - Chapter Drawer Sheet
private enum ReaderEdgeHint: Equatable {
    case loadingNext
    case lastChapter
    case chapterStart

    var message: (title: String, subtitle: String?) {
        switch self {
        case .loadingNext: return ("Fim do capítulo", "Carregando o próximo…")
        case .lastChapter: return ("Fim do capítulo", "Não há próximo capítulo")
        case .chapterStart: return ("Início do capítulo", nil)
        }
    }
}

private extension String {
    var message: (title: String, subtitle: String?) { (self, nil) }
}

private struct ReaderHintView: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.subheadline.bold())
                .foregroundStyle(.white)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(2)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        // Mesmo fundo da ReaderFloatingBar, legível sobre páginas claras.
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.13, green: 0.13, blue: 0.14).opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 12, x: 0, y: 6)
        )
        .padding(.horizontal, 32)
    }
}

// MARK: - Reader Scroll
/// Rola o UIScrollView por trás do Webtoon. No iOS 17 o ScrollView do SwiftUI só rola até uma
/// view, e páginas de webtoon costumam ser mais altas que a tela.
private final class ReaderScroller {
    weak var scrollView: UIScrollView?
    /// Destino da última rolagem animada: cliques seguidos partem dele, não do meio da animação.
    private var pending: (offset: CGPoint, until: Date)?

    private func baseOffset(of scrollView: UIScrollView) -> CGPoint {
        // Se o usuário arrastou, vale a posição real.
        if let pending, pending.until > Date(), !scrollView.isTracking, !scrollView.isDecelerating {
            return pending.offset
        }
        return scrollView.contentOffset
    }

    /// Rola uma fração da altura visível. Retorna false se já estava no limite
    /// e nil se o scroll view ainda não foi encontrado.
    func scroll(byScreens fraction: CGFloat) -> Bool? {
        guard let scrollView else { return nil }
        let inset = scrollView.adjustedContentInset
        let visibleHeight = scrollView.bounds.height - inset.top - inset.bottom
        let minY = -inset.top
        let maxY = max(minY, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        let current = baseOffset(of: scrollView)
        let target = min(max(current.y + visibleHeight * fraction, minY), maxY)
        guard abs(target - current.y) > 1 else { return false }
        pending = (CGPoint(x: current.x, y: target), Date().addingTimeInterval(1))
        scrollView.setContentOffset(CGPoint(x: current.x, y: target), animated: true)
        return true
    }
}

/// Entrega ao `ReaderScroller` o UIScrollView que o SwiftUI cria por trás do ScrollView.
private struct ScrollViewProbe: UIViewRepresentable {
    let scroller: ReaderScroller

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.onAttach = { [scroller] scrollView in
            scroller.scrollView = scrollView
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {}

    final class ProbeView: UIView {
        var onAttach: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let scrollView = view as? UIScrollView {
                    onAttach?(scrollView)
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
