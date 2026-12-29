// A lista inicial adiada depende do total informado pela NexusToons.
#if NEXUS_INTEGRATION
import Foundation
import SwiftData
import Testing
@testable import MihonReader

// MARK: - Servidor falso

/// NexusToons com 500 capítulos: a busca devolve só os 3 últimos + `chapterCount`; os detalhes, todos.
private final class ColdStub: URLProtocol, @unchecked Sendable {
    static let host = "nbr7-cold.invalid"
    static let lock = NSLock()
    static let total = 500
    /// Envio do capítulo mais novo.
    static let newest = Date(timeIntervalSince1970: 1_780_000_000)

    struct Behavior {
        var includesCount = true
        var includesWork = true
        var isNsfw = false
        var failing = false
    }

    nonisolated(unsafe) static var paths: [String] = []
    nonisolated(unsafe) static var bytes = 0
    nonisolated(unsafe) static var behavior = Behavior()

    static func reset(_ behavior: Behavior = Behavior()) {
        lock.withLock { paths = []; bytes = 0; self.behavior = behavior }
    }
    static var snapshot: (paths: [String], bytes: Int) { lock.withLock { (paths, bytes) } }

    static func chapter(_ number: Int) -> [String: Any] {
        ["id": 1_000 + number, "number": "\(number)", "title": NSNull(),
         "createdAt": ISO8601DateFormatter().string(from: newest.addingTimeInterval(Double(number - total) * 86_400))]
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let behavior = Self.lock.withLock { Self.behavior }
        let root: [String: Any]
        if url.path == "/api/mangas" {
            var item: [String: Any] = [
                "slug": "obra-longa", "title": "Obra Longa", "isNsfw": behavior.isNsfw,
                "lastChapterAt": ISO8601DateFormatter().string(from: Self.newest),
                "chapters": (Self.total - 2...Self.total).reversed().map(Self.chapter),
            ]
            if behavior.includesCount { item["chapterCount"] = Self.total }
            root = ["data": behavior.includesWork ? [item] : [], "page": 1, "pages": 1]
        } else {
            root = ["slug": "obra-longa", "title": "Obra Longa", "status": "ongoing", "isNsfw": behavior.isNsfw,
                    "chapters": (1...Self.total).reversed().map(Self.chapter)]
        }
        let body = try! JSONSerialization.data(withJSONObject: root)
        Self.lock.withLock { Self.paths.append(url.path); Self.bytes += body.count }
        let response = HTTPURLResponse(url: url, statusCode: behavior.failing ? 500 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json", "Cache-Control": "no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Outra fonte da mesma obra, sem total na listagem.
private final class OtherSource: MangaSource, @unchecked Sendable {
    let id = "outra"
    let name = "Outra"
    let language: String
    let baseUrl = "https://outra.invalid"

    init(language: String = "pt-BR") { self.language = language }

    func fetchPopular(page: Int) async throws -> SourceMangaPage { .empty }
    func fetchLatest(page: Int) async throws -> SourceMangaPage { .empty }
    func search(query: String, page: Int) async throws -> SourceMangaPage { .empty }
    func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] { [] }
    func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        (SourceMangaDetail(remoteUrl: remoteUrl, title: "Obra Longa"), [
            SourceChapterItem(remoteUrl: "/c/500", name: "Capítulo 500", chapterNumber: 500, orderIndex: 0, uploadDate: ColdStub.newest),
        ])
    }
}

// MARK: - Testes

/// Detectar capítulo novo é barato; preencher a lista inicial é completo. Em nenhum caminho uma
/// lista parcial pode virar a lista da obra.
@MainActor
@Suite(.serialized)
struct LibraryColdListTests {
    private static let slug = "obra-longa"
    private let nexus = NexusToonsSource(baseUrl: "https://\(ColdStub.host)", http: HTTPClient(protocolClasses: [ColdStub.self]))
    private let nexusRef = WorkSourceRef(sourceId: "nexustoons", sourceName: "NexusToons", remoteUrl: slug, title: "Obra Longa", coverUrl: nil, languages: ["pt-BR"])
    private let otherRef = WorkSourceRef(sourceId: "outra", sourceName: "Outra", remoteUrl: "/o", title: "Obra Longa", coverUrl: nil, languages: [])
    /// A obra entrou na biblioteca um dia depois do último lançamento.
    private let followed = ColdStub.newest.addingTimeInterval(86_400)

    private func lookup(other: OtherSource = OtherSource()) -> LibraryChapterRefresh.SourceLookup {
        let nexus = self.nexus
        return { $0 == "nexustoons" ? nexus : ($0 == "outra" ? other : nil) }
    }

    private func request(_ refs: [WorkSourceRef]? = nil) -> LibraryChapterRefresh.Request {
        let refs = refs ?? [nexusRef]
        return LibraryChapterRefresh.Request(
            work: UnifiedWork(id: refs[0].id, title: "Obra Longa", coverUrl: nil, refs: refs)!,
            preferredLanguage: "pt-BR", deferListSince: followed
        )
    }

    private func load(_ request: LibraryChapterRefresh.Request, round: LibraryChapterRefresh.Round = .init()) async -> WorkLoadState {
        await LibraryChapterRefresh.load(request, filter: .portuguese, round: round, sources: lookup())
    }

    private func library() throws -> (container: ModelContainer, context: ModelContext, manga: Manga) {
        let schema = ModelStore.schema
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let manga = Manga(sourceId: "nexustoons", remoteUrl: Self.slug, title: "Obra Longa", isFavorite: true)
        manga.favoriteAt = followed
        manga.sourcesJSON = UnifiedWork(ref: nexusRef).refsJSON
        context.insert(manga)
        try context.save()
        return (container, context, manga)
    }

    private func persist(_ state: WorkLoadState, _ manga: Manga, _ container: ModelContainer) async throws -> [SourceChapterItem] {
        try await LibraryUpdater.persist([(mangaId: manga.id, state: state)], container: container, now: followed.addingTimeInterval(86_400 * 30),
                                         refreshMetadata: false, filter: .portuguese)[0].get()
    }

    /// Lê num contexto novo: o que está de fato gravado.
    private func saved(_ container: ModelContainer) throws -> (manga: Manga, chapters: [Chapter], context: ModelContext) {
        let context = ModelContext(container)
        return (try #require(try context.fetch(FetchDescriptor<Manga>()).first), try context.fetch(FetchDescriptor<Chapter>()), context)
    }

    // MARK: Detecção

    @Test func coldWorkCostsOneListingAndDeclaresTheTotal() async throws {
        ColdStub.reset()
        var full = request()
        full.deferListSince = nil
        #expect(await load(full).chapters.count == ColdStub.total)
        let before = ColdStub.snapshot

        ColdStub.reset()
        let state = await load(request())
        let after = ColdStub.snapshot
        #expect(after.paths == ["/api/mangas"])
        #expect(state.chapters.isEmpty)
        #expect(state.failures.isEmpty)
        #expect(state.deferredList?.refId == nexusRef.id)
        #expect(state.deferredList?.summary.chapterCount == ColdStub.total)
        #expect(before.paths == ["/api/manga/\(Self.slug)"])
        #expect(after.bytes * 20 < before.bytes)
    }

    /// Tudo o que impede garantir "nada escondido" volta para a lista completa.
    @Test func anyDoubtLoadsTheWholeList() async {
        var released = request()
        released.deferListSince = ColdStub.newest.addingTimeInterval(-86_400)
        var hiddenScans = request()
        hiddenScans.excludedScanlators = ["Outra Scan"]
        var metadata = request()
        metadata.needsDetail = true
        var reconcile = request()
        reconcile.reconcileAllSources = true
        var signaled = request()
        signaled.signals = [nexusRef.id: LibraryRecentUpdates.Signal(SourceChapterSummary(
            chapterCount: 500, latestChapterName: "Cap. 500", latestChapterDate: ColdStub.newest))!]
        for (name, request) in [("lançou depois", released), ("scans escondidas", hiddenScans), ("metadados", metadata),
                                ("reconciliação", reconcile), ("sinal", signaled)] {
            ColdStub.reset()
            let state = await load(request)
            #expect(state.chapters.count == ColdStub.total, "\(name)")
            #expect(state.deferredList == nil, "\(name)")
            #expect(state.partialRefs.isEmpty, "\(name)")
        }

        for behavior in [ColdStub.Behavior(includesCount: false), ColdStub.Behavior(includesWork: false)] {
            ColdStub.reset(behavior)
            let state = await load(request())
            #expect(state.chapters.count == ColdStub.total)
            #expect(state.deferredList == nil)
        }
    }

    @Test func adultWorkIsNeverDeferred() async {
        ColdStub.reset(.init(isNsfw: true))
        let state = await load(request())
        #expect(state.deferredList == nil)
        #expect(state.isAdult)
    }

    /// Capítulos de outro idioma já carregados seriam gravados sozinhos se a lista fosse adiada.
    @Test func chaptersFromAnotherSourceDoNotReplaceTheDeferredTotal() async {
        ColdStub.reset()
        var request = request([otherRef, nexusRef])
        request.preferredSourceId = "outra"
        let english = OtherSource(language: "en")
        let state = await LibraryChapterRefresh.load(request, filter: .all, sources: lookup(other: english))
        #expect(state.deferredList == nil)
        #expect(state.chapters.filter { $0.sourceId == "nexustoons" }.count == ColdStub.total)
    }

    @Test func failingSourceReportsErrorInsteadOfATotal() async {
        ColdStub.reset(.init(failing: true))
        let state = await load(request())
        #expect(state.deferredList == nil)
        #expect(state.chapters.isEmpty)
        #expect(!state.failures.isEmpty)
    }

    /// "Recentes" mostrando o capítulo que já era o mais novo não pode disparar a lista completa.
    @Test func summarySignalMatchesTheCatalogSignal() async throws {
        ColdStub.reset()
        let item = try #require(try await nexus.fetchLatest(page: 1).items.first)
        let summary = try #require(try await nexus.fetchChapterSummary(remoteUrl: Self.slug))
        #expect(LibraryRecentUpdates.Signal(item) == LibraryRecentUpdates.Signal(summary))
        #expect(summary.newestUpload == ColdStub.newest)
    }

    @Test func routerForwardsTheSummary() async throws {
        ColdStub.reset()
        let raw = nexus
        let definition = SourceDefinition(id: "nexustoons", name: "NexusToons", lang: "pt-BR", baseUrl: "https://\(ColdStub.host)",
                                          tier: .native, contentWarning: "SAFE", engine: SourceEngineConfig(type: "nexustoons"))
        let router = SourceRouter(definitions: [definition], defaults: UserDefaults(suiteName: "cold-\(UUID().uuidString)")!,
                                  rawSourceFactory: { _, _ in raw })
        let routed = try #require(router.getSource(id: "nexustoons"))
        #expect(routed.supportsChapterSummary)
        #expect(try await routed.fetchChapterSummary(remoteUrl: Self.slug)?.chapterCount == ColdStub.total)
    }

    /// A página da obra é a mesma para qualquer idioma pedido.
    @Test func roundDownloadsDetailsOncePerReference() async {
        ColdStub.reset()
        let round = LibraryChapterRefresh.Round()
        var any = request()
        any.deferListSince = nil
        var portuguese = any
        any.preferredLanguage = nil
        portuguese.preferredLanguage = "pt"
        #expect(await load(any, round: round).chapters.count == ColdStub.total)
        #expect(await load(portuguese, round: round).chapters.count == ColdStub.total)
        #expect(ColdStub.snapshot.paths == ["/api/manga/\(Self.slug)"])
    }

    // MARK: Banco

    /// Adiada, a obra mostra o total certo e nenhum capítulo é gravado como se fosse a lista.
    @Test func deferredListShowsTheTotalAndSavesNoPartialList() async throws {
        ColdStub.reset()
        let (container, _, manga) = try library()
        #expect(try await persist(await load(request()), manga, container).isEmpty)
        let saved = try saved(container)
        #expect(saved.chapters.isEmpty)
        #expect(saved.manga.chapterCount == ColdStub.total)
        #expect(saved.manga.unreadCount == ColdStub.total)
        #expect(saved.manga.latestUploadAt == ColdStub.newest)
        #expect(await LibraryUpdater.chapterListStates(container: container, mangaIds: [manga.id]) == [manga.id: .untouched])

        // Recalcular sem registros não zera o contador.
        ChapterStore.refreshUnreadCount(manga: saved.manga, context: saved.context)
        ChapterStore.refreshStats(manga: saved.manga, records: [])
        #expect(saved.manga.unreadCount == ColdStub.total)
        #expect(saved.manga.chapterCount == ColdStub.total)
    }

    /// Usar a lista baixa todos os capítulos, uma vez só; eles não viram novidade.
    @Test func usingTheListLoadsEveryChapterOnce() async throws {
        ColdStub.reset()
        let (container, context, manga) = try library()
        _ = try await persist(await load(request()), manga, container)

        ColdStub.reset()
        #expect(await LibraryUpdater.loadMissingChapterLists([manga], context: context, sources: lookup()).isEmpty)
        #expect(ColdStub.snapshot.paths == ["/api/manga/\(Self.slug)"])
        let saved = try saved(container)
        #expect(Set(saved.chapters.map(\.chapterNumber)) == Set((1...ColdStub.total).map(Double.init)))
        #expect(saved.manga.unreadCount == ColdStub.total)
        #expect(saved.chapters.allSatisfy { $0.dateFetch == followed })
        // "Continuar" começa do primeiro capítulo, não do mais novo da listagem.
        let target = try #require(LibraryViewModel().readingTarget(for: saved.manga, context: saved.context))
        #expect(target.chapters[target.index].chapterNumber == 1)

        ColdStub.reset()
        #expect(await LibraryUpdater.loadMissingChapterLists([manga], context: context, sources: lookup()).isEmpty)
        #expect(ColdStub.snapshot.paths.isEmpty)
    }

    @Test func failureToLoadTheListIsReportedAndKeepsTheTotal() async throws {
        ColdStub.reset()
        let (container, context, manga) = try library()
        _ = try await persist(await load(request()), manga, container)
        ColdStub.reset(.init(failing: true))
        #expect(await LibraryUpdater.loadMissingChapterLists([manga], context: context, sources: lookup()) == [manga.id])
        let saved = try saved(container)
        #expect(saved.manga.unreadCount == ColdStub.total)
        #expect(saved.chapters.isEmpty)
    }

    /// Capítulo lançado depois: a lista inteira entra de uma vez e só o lançamento vira novidade.
    @Test func releaseAfterDeferralBringsEverythingAndNotifiesOnlyTheNewOne() async throws {
        ColdStub.reset()
        let (container, context, manga) = try library()
        _ = try await persist(await load(request()), manga, container)

        let since = ColdStub.newest.addingTimeInterval(-43_200)
        manga.favoriteAt = since
        try context.save()
        var later = request()
        later.deferListSince = since
        let new = try await persist(await load(later), manga, container)
        #expect(new.map(\.chapterNumber) == [Double(ColdStub.total)])
        #expect(try saved(container).chapters.count == ColdStub.total)
    }

    /// Ler antes de a lista chegar desconta do total em vez de substituí-lo, e a obra deixa de ser adiável.
    @Test func looseProgressKeepsTheRemainingTotal() async throws {
        ColdStub.reset()
        let (container, _, manga) = try library()
        let state = await load(request())
        _ = try await persist(state, manga, container)
        let first = try saved(container)
        let chapter = SourceChapterItem(remoteUrl: "1001", name: "Capítulo 1", chapterNumber: 1, orderIndex: 499, language: "pt-BR",
                                        sourceId: "nexustoons", mangaRemoteUrl: Self.slug)
        ChapterStore.setRead(true, chapter: chapter, mangaId: manga.id, context: first.context)
        #expect(try saved(container).manga.unreadCount == ColdStub.total - 1)
        #expect(await LibraryUpdater.chapterListStates(container: container, mangaIds: [manga.id]) == [manga.id: .progressOnly])

        // Um resumo atrasado não apaga o progresso.
        _ = try await persist(state, manga, container)
        #expect(try saved(container).manga.unreadCount == ColdStub.total - 1)
    }

    // MARK: Alcance da consulta

    @Test func scopeNeverLimitsAWorkWithoutASavedList() {
        for state in [LibraryUpdater.ChapterListState.untouched, .progressOnly] {
            #expect(LibraryUpdater.fetchScope(listState: state, hasSignals: true, isFullCheck: false, isRecentRound: true, refreshMetadata: false) == .regular)
        }
        func scope(_ state: LibraryUpdater.ChapterListState, full: Bool = false, recent: Bool = false, metadata: Bool = false) -> LibraryUpdater.FetchScope {
            LibraryUpdater.fetchScope(listState: state, hasSignals: false, isFullCheck: full, isRecentRound: recent, refreshMetadata: metadata)
        }
        #expect(LibraryUpdater.fetchScope(listState: .synced, hasSignals: true, isFullCheck: false, isRecentRound: true, refreshMetadata: false) == .signalsOnly)
        #expect(scope(.untouched) == .deferrable)
        #expect(scope(.progressOnly) == .regular)
        #expect(scope(.synced) == .regular)
        #expect(scope(.untouched, full: true) == .regular)
        #expect(scope(.untouched, recent: true) == .regular)
        #expect(scope(.untouched, metadata: true) == .regular)
    }

    /// Sem lista salva, o sinal de uma fonte secundária não esconde os capítulos da principal.
    @Test func signalFromAnotherSourceKeepsThePrimaryList() async {
        ColdStub.reset()
        var request = request([nexusRef, otherRef])
        request.signals = [otherRef.id: LibraryRecentUpdates.Signal(SourceChapterSummary(
            chapterCount: 1, latestChapterName: "Cap. 500", latestChapterDate: nil))!]
        let state = await load(request)
        #expect(Set(state.chapters.map(\.sourceId)) == ["nexustoons", "outra"])
        #expect(state.chapters.filter { $0.sourceId == "nexustoons" }.count == ColdStub.total)
    }
}
#endif
