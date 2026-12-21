import Foundation
import Testing
@testable import MihonReader

/// Registro das idas à "rede" das fontes de teste.
private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func append(_ call: String) { lock.lock(); list.append(call); lock.unlock() }
    var calls: [String] { lock.lock(); defer { lock.unlock() }; return list }
}

/// Fonte sem rede: devolve capítulos, lista vazia, erro ou bloqueio anti-bot, conforme o caso.
private final class PlanStubSource: MangaSource, @unchecked Sendable {
    enum Behavior {
        case chapters(Int)
        /// Fonte multi-idioma: capítulos em cada idioma da lista.
        case multi([String: Int])
        case empty
        case fail
        case blocked
    }

    let id: String
    let name: String
    let language: String
    let baseUrl = ""
    private let behavior: Behavior
    private let log: CallLog

    init(_ id: String, language: String, _ behavior: Behavior, log: CallLog) {
        self.id = id
        self.name = "Fonte \(id.uppercased())"
        self.language = language
        self.behavior = behavior
        self.log = log
    }

    func fetchPopular(page: Int) async throws -> SourceMangaPage { .empty }
    func fetchLatest(page: Int) async throws -> SourceMangaPage { .empty }
    func search(query: String, page: Int) async throws -> SourceMangaPage {
        log.append("search:\(id)")
        return .empty
    }
    func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] { [] }

    func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        log.append("\(id):\(remoteUrl)")
        let detail = SourceMangaDetail(remoteUrl: remoteUrl, title: "Obra")
        switch behavior {
        case .chapters(let count):
            return (detail, Self.chapters(count, language: nil))
        case .multi(let counts):
            return (detail, counts.sorted { $0.key < $1.key }.flatMap { Self.chapters($0.value, language: $0.key) })
        case .empty:
            return (detail, [])
        case .fail:
            throw HTTPError.badStatus(500)
        case .blocked:
            throw HTTPError.blocked
        }
    }

    private static func chapters(_ count: Int, language: String?) -> [SourceChapterItem] {
        (1...max(count, 1)).prefix(count).map {
            SourceChapterItem(remoteUrl: "/c\($0)-\(language ?? "")", name: "Cap. \($0)", chapterNumber: Double($0), orderIndex: $0, language: language)
        }
    }
}

@Suite(.serialized)
struct WorkLoaderPlanTests {
    private func ref(_ source: String, _ url: String = "/obra", languages: [String]) -> WorkSourceRef {
        WorkSourceRef(sourceId: source, sourceName: "Fonte \(source.uppercased())", remoteUrl: url, title: "Obra", coverUrl: nil, languages: languages)
    }

    private func work(_ refs: [WorkSourceRef]) -> UnifiedWork {
        UnifiedWork(id: refs[0].id, title: "Obra", coverUrl: nil, refs: refs)!
    }

    private func lookup(_ sources: [PlanStubSource]) -> WorkLoader.SourceLookup {
        let byId = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0 as MangaSource) })
        return { byId[$0] }
    }

    /// Grafo de teste: inglês com 6 na "big" e 1 na "small"; português com 5 na "ptbig" e 3 na "ptsmall".
    /// Escala pequena de propósito (estimativa < 10): a regra "bem abaixo do estimado" tem testes próprios.
    private let tsv = """
    big\tsmall\tptbig\tptsmall\tmd\tadultx
    0|en|6|/obra\t1|en|1|/obra\t2|pt-BR|5|/obra\t3|pt-BR|3|/obra\t4|fr||md-uuid\t5|en|999|/obra
    """

    private var graph: WorkGraph { WorkGraph(tsv: Data(tsv.utf8)) }
    private var graphProvider: WorkLoader.GraphProvider {
        let graph = self.graph
        return { graph }
    }
    private let noGraph: WorkLoader.GraphProvider = { nil }

    // MARK: - Plano

    @Test func primaryIsSourceWithMostChaptersPerLanguage() {
        let refs = [ref("small", languages: ["en"]), ref("big", languages: ["en"]),
                    ref("ptsmall", languages: ["pt-BR"]), ref("ptbig", languages: ["pt-BR"])]
        let plans = WorkLoader.languagePlans(
            work: work(refs), filter: .all, preferredLanguage: nil, preferredSourceId: nil,
            counts: WorkLoader.graphCounts(for: refs, graph: graph), sources: { _ in nil }
        )
        // Português primeiro (filtro), inglês depois; em cada um, a com mais capítulos.
        #expect(plans.map(\.language) == ["pt", "en"])
        #expect(plans[0].candidates.map(\.sourceId) == ["ptbig", "ptsmall"])
        #expect(plans[1].candidates.map(\.sourceId) == ["big", "small"])
        #expect(plans[1].estimatedChapters == 6)
    }

    @Test func preferredSourceWinsOverChapterCount() {
        let refs = [ref("big", languages: ["en"]), ref("small", languages: ["en"])]
        let plans = WorkLoader.languagePlans(
            work: work(refs), filter: .all, preferredLanguage: nil, preferredSourceId: "small",
            counts: WorkLoader.graphCounts(for: refs, graph: graph), sources: { _ in nil }
        )
        #expect(plans.first?.candidates.map(\.sourceId) == ["small", "big"])
    }

    @Test func libraryOrderUsesGraphCountWithinPreferredLanguage() {
        let refs = [ref("ptsmall", languages: ["pt-BR"]), ref("small", languages: ["en"]),
                    ref("big", languages: ["en"]), ref("ptbig", languages: ["pt-BR"])]
        let ordered = WorkLoader.refsToLoad(work: work(refs), filter: .all, preferredLanguage: "en",
                                            maxRefs: 4, graph: graph, sources: { _ in nil })
        #expect(ordered.map(\.sourceId) == ["big", "small"])
        // Sem grafo, continua a ordem de antes (referência principal, depois nome).
        let withoutGraph = WorkLoader.refsToLoad(work: work(refs), filter: .all, preferredLanguage: "pt-BR",
                                                 maxRefs: 4, sources: { _ in nil })
        #expect(withoutGraph.map(\.sourceId) == ["ptsmall", "ptbig"])
        // A fonte preferida (ou a da última leitura) continua primeiro.
        let preferred = WorkLoader.refsToLoad(work: work(refs), filter: .all, preferredLanguage: "pt-BR",
                                              preferredSourceId: "ptsmall", maxRefs: 4, graph: graph, sources: { _ in nil })
        #expect(preferred.map(\.sourceId) == ["ptsmall", "ptbig"])
    }

    // MARK: - Carga

    @Test func loadsOnlyThePrimaryOfEachLanguageWhenItWorks() async {
        let log = CallLog()
        let sources = [PlanStubSource("big", language: "en", .chapters(5), log: log),
                       PlanStubSource("small", language: "en", .chapters(1), log: log),
                       PlanStubSource("ptbig", language: "pt-BR", .chapters(4), log: log),
                       PlanStubSource("ptsmall", language: "pt-BR", .chapters(2), log: log)]
        let refs = [ref("small", languages: ["en"]), ref("big", languages: ["en"]),
                    ref("ptsmall", languages: ["pt-BR"]), ref("ptbig", languages: ["pt-BR"])]
        let loader = WorkLoader(work: work(refs), filter: .all, graph: graphProvider, sources: lookup(sources))
        await loader.load()

        #expect(Set(log.calls) == ["big:/obra", "ptbig:/obra"])
        #expect(loader.state.chaptersByLanguage["en"]?.count == 5)
        #expect(loader.state.chaptersByLanguage["pt-BR"]?.count == 4)
        let en = loader.state.languageStatus["en"]
        #expect(en?.currentRefId == "big:/obra")
        #expect(en?.reserveRefIds == ["small:/obra"])
        #expect(en?.resolved == true)
        #expect(loader.state.estimatedChapters(language: "en") == 6)
    }

    @Test func fallsBackWhenPrimaryFailsIsBlockedOrEmpty() async {
        for behavior in [PlanStubSource.Behavior.fail, .blocked, .empty] {
            let log = CallLog()
            let sources = [PlanStubSource("big", language: "en", behavior, log: log),
                           PlanStubSource("small", language: "en", .chapters(1), log: log)]
            let refs = [ref("small", languages: ["en"]), ref("big", languages: ["en"])]
            let loader = WorkLoader(work: work(refs), filter: .english, graph: graphProvider, sources: lookup(sources))
            await loader.load()

            #expect(log.calls == ["big:/obra", "small:/obra"])
            #expect(loader.state.chaptersByLanguage["en"]?.count == 1)
            #expect(loader.state.languageStatus["en"]?.currentRefId == "small:/obra")
            if case .blocked = behavior { #expect(loader.state.blockedRefs.map(\.sourceId) == ["big"]) }
        }
    }

    @Test func unavailableSourceFallsBack() async {
        let log = CallLog()
        // "big" não existe no roteador: conta como falha e a reserva entra.
        let sources = [PlanStubSource("small", language: "en", .chapters(2), log: log)]
        let refs = [ref("big", languages: ["en"]), ref("small", languages: ["en"])]
        let loader = WorkLoader(work: work(refs), filter: .english, graph: graphProvider, sources: lookup(sources))
        await loader.load()
        #expect(log.calls == ["small:/obra"])
        #expect(loader.requestedRefIds == ["big:/obra", "small:/obra"])
        #expect(loader.state.failures.count == 1)
    }

    @Test func preferredSourceIsConsultedFirstAndAlone() async {
        let log = CallLog()
        let sources = [PlanStubSource("big", language: "en", .chapters(5), log: log),
                       PlanStubSource("small", language: "en", .chapters(1), log: log)]
        let refs = [ref("big", languages: ["en"]), ref("small", languages: ["en"])]
        let loader = WorkLoader(work: work(refs), filter: .english, preferredSourceId: "small",
                                graph: graphProvider, sources: lookup(sources))
        await loader.load()
        #expect(log.calls == ["small:/obra"])
    }

    @Test func graphAddsMissingRefsAndSkipsMangaDexLookup() async {
        let log = CallLog()
        let sources = [PlanStubSource("big", language: "en", .chapters(5), log: log),
                       PlanStubSource("small", language: "en", .chapters(1), log: log),
                       PlanStubSource("ptbig", language: "pt-BR", .chapters(4), log: log),
                       PlanStubSource("ptsmall", language: "pt-BR", .chapters(2), log: log),
                       PlanStubSource("mangadex", language: "all", .chapters(1), log: log)]
        // A obra só conhece a "small"; "md" e "adultx" não existem no roteador (fora do catálogo / +18).
        let base = work([ref("small", languages: ["en"])])
        let loader = WorkLoader(work: base, filter: .all, excludedRefIds: ["ptsmall:/obra"],
                                graph: graphProvider, sources: lookup(sources))
        await loader.load()

        let ids = Set(loader.state.work.refs.map(\.id))
        #expect(ids == ["small:/obra", "big:/obra", "ptbig:/obra"])
        let added = loader.state.work.refs.first { $0.sourceId == "ptbig" }
        #expect(added?.sourceName == "Fonte PTBIG")
        #expect(added?.languages == ["pt-BR"])
        #expect(added?.title == "Obra")
        #expect(added?.coverUrl == nil)
        #expect(loader.state.knownSourceCount == 3)
        // A principal do inglês passa a ser a do grafo com mais capítulos.
        #expect(Set(log.calls) == ["big:/obra", "ptbig:/obra"])
        #expect(!loader.didLookupOtherLanguages)
        #expect(!log.calls.contains("search:mangadex"))
    }

    @Test func mangaDexLookupStillRunsForWorksOutsideTheGraph() async {
        let log = CallLog()
        let sources = [PlanStubSource("solo", language: "en", .chapters(3), log: log),
                       PlanStubSource("mangadex", language: "all", .chapters(1), log: log)]
        let loader = WorkLoader(work: work([ref("solo", languages: ["en"])]), filter: .all,
                                graph: graphProvider, sources: lookup(sources))
        await loader.load()
        #expect(loader.didLookupOtherLanguages)
        #expect(log.calls.contains("search:mangadex"))
        #expect(log.calls.contains("solo:/obra"))
    }

    @Test func multiLanguageRefServesEveryLanguageWithOneRequest() async {
        let log = CallLog()
        let sources = [PlanStubSource("multi", language: "all", .multi(["en": 3, "es": 2]), log: log),
                       PlanStubSource("big", language: "en", .chapters(5), log: log)]
        // A multi-idioma é a única do espanhol e reserva do inglês (onde "big" tem mais capítulos).
        let refs = [ref("multi", languages: ["en", "es"]), ref("big", languages: ["en"])]
        let loader = WorkLoader(work: work(refs), filter: .all, graph: graphProvider, sources: lookup(sources))
        await loader.load()
        #expect(log.calls.filter { $0 == "multi:/obra" }.count == 1)
        #expect(loader.state.languageStatus["en"]?.currentRefId == "big:/obra")
        #expect(loader.state.languageStatus["es"]?.resolved == true)
        #expect(loader.state.chaptersByLanguage["es"]?.count == 2)
    }

    @Test func multiLanguageReserveIsReusedWithoutAnotherRequest() async {
        let log = CallLog()
        let sources = [PlanStubSource("multi", language: "all", .multi(["en": 3, "es": 2]), log: log),
                       PlanStubSource("big", language: "en", .fail, log: log)]
        let refs = [ref("multi", languages: ["en", "es"]), ref("big", languages: ["en"])]
        let loader = WorkLoader(work: work(refs), filter: .all, graph: graphProvider, sources: lookup(sources))
        await loader.load()
        // "big" falhou: o inglês cai na multi-idioma, que já tinha respondido pelo espanhol.
        #expect(log.calls.filter { $0 == "multi:/obra" }.count == 1)
        #expect(loader.state.languageStatus["en"]?.currentRefId == "multi:/obra")
        #expect(loader.state.chaptersByLanguage["en"]?.count == 3)
    }

    @Test func hiddenSourceIsNotUsedAsPrimary() async {
        let log = CallLog()
        let sources = [PlanStubSource("big", language: "en", .chapters(5), log: log),
                       PlanStubSource("small", language: "en", .chapters(1), log: log)]
        let refs = [ref("big", languages: ["en"]), ref("small", languages: ["en"])]
        let loader = WorkLoader(work: work(refs), filter: .english, excludedSourceIds: ["big"],
                                graph: graphProvider, sources: lookup(sources))
        await loader.load()
        #expect(log.calls == ["small:/obra"])
    }

    @Test func detachedRefsStoreRoundTrip() throws {
        let defaults = try #require(UserDefaults(suiteName: "detached-\(UUID().uuidString)"))
        DetachedSourceRefs.add("a:/1", forWork: "w", defaults: defaults)
        DetachedSourceRefs.add("b:/2", forWork: "w", defaults: defaults)
        #expect(DetachedSourceRefs.ids(forWork: "w", defaults: defaults) == ["a:/1", "b:/2"])
        DetachedSourceRefs.remove("a:/1", forWork: "w", defaults: defaults)
        #expect(DetachedSourceRefs.ids(forWork: "w", defaults: defaults) == ["b:/2"])
        #expect(DetachedSourceRefs.ids(forWork: "outra", defaults: defaults).isEmpty)
    }

    // MARK: - Um idioma por vez (detalhe)

    @Test func lazyLoadsOnlyFirstLanguageUntilTabIsTapped() async {
        let log = CallLog()
        let sources = [PlanStubSource("big", language: "en", .chapters(5), log: log),
                       PlanStubSource("small", language: "en", .chapters(1), log: log),
                       PlanStubSource("ptbig", language: "pt-BR", .chapters(4), log: log)]
        let refs = [ref("small", languages: ["en"]), ref("big", languages: ["en"]), ref("ptbig", languages: ["pt-BR"])]
        let loader = WorkLoader(work: work(refs), filter: .english, lazyLanguages: true, graph: graphProvider, sources: lookup(sources))
        await loader.load()

        // Só a principal do idioma inicial foi à rede; o português espera com a estimativa do grafo.
        #expect(log.calls == ["big:/obra"])
        let pt = loader.state.languageStatus["pt"]
        #expect(pt?.active == false)
        #expect(pt?.resolved == false)
        #expect(pt?.estimatedChapters == 5)

        await loader.loadLanguage("pt-BR")
        #expect(log.calls == ["big:/obra", "ptbig:/obra"])
        #expect(loader.state.chaptersByLanguage["pt-BR"]?.count == 4)
        #expect(loader.state.languageStatus["pt"]?.resolved == true)
    }

    @Test func lazyMovesToNextLanguageWhenFirstHasNoWorkingSource() async {
        let log = CallLog()
        let sources = [PlanStubSource("big", language: "en", .fail, log: log),
                       PlanStubSource("small", language: "en", .empty, log: log),
                       PlanStubSource("ptbig", language: "pt-BR", .chapters(4), log: log)]
        let refs = [ref("big", languages: ["en"]), ref("small", languages: ["en"]), ref("ptbig", languages: ["pt-BR"])]
        let loader = WorkLoader(work: work(refs), filter: .english, lazyLanguages: true, graph: graphProvider, sources: lookup(sources))
        await loader.load()

        // Inglês esgotou (principal e reserva): o próximo idioma entra sozinho para a tela não ficar vazia.
        #expect(log.calls == ["big:/obra", "small:/obra", "ptbig:/obra"])
        #expect(loader.state.languageStatus["en"]?.exhausted == true)
        #expect(loader.state.chaptersByLanguage["pt-BR"]?.count == 4)
    }

    @Test func requeueAfterCancelLetsTheLanguageLoadLater() {
        let refs = [ref("big", languages: ["en"]), ref("small", languages: ["en"])]
        let plan = LanguagePlan(language: "en", candidates: refs, estimatedChapters: 352)
        var scheduler = LoadScheduler(plans: [plan])
        #expect(scheduler.next()?.sourceId == "big")
        #expect(scheduler.next() == nil)
        // Carga cancelada com "big" em voo: ela volta para a fila em vez de travar o idioma.
        scheduler.requeue(["big:/obra"])
        #expect(scheduler.next()?.sourceId == "big")
    }

    @Test func lazyAlsoLoadsSourcesWithoutKnownLanguage() async {
        let log = CallLog()
        let sources = [PlanStubSource("big", language: "en", .chapters(5), log: log),
                       PlanStubSource("multi", language: "all", .multi(["es": 3]), log: log)]
        let refs = [ref("big", languages: ["en"]), ref("multi", "/m", languages: [])]
        let loader = WorkLoader(work: work(refs), filter: .english, lazyLanguages: true, graph: noGraph, sources: lookup(sources))
        await loader.load()
        // A fonte sem idioma não tem aba para ser tocada: vai junto com o idioma inicial.
        #expect(Set(log.calls) == ["big:/obra", "multi:/m"])
        #expect(loader.state.chaptersByLanguage["es"]?.count == 3)
    }

    // MARK: - Obras fora do grafo

    @Test func listingChapterNumberRanksSourcesOutsideTheGraph() {
        let small = WorkSourceRef(sourceId: "a", sourceName: "A", remoteUrl: "/x", title: "Obra", coverUrl: nil, languages: ["en"], latestChapter: 12)
        let big = WorkSourceRef(sourceId: "b", sourceName: "B", remoteUrl: "/y", title: "Obra", coverUrl: nil, languages: ["en"], latestChapter: 140)
        let refs = [small, big]
        let plans = WorkLoader.languagePlans(
            work: work(refs), filter: .all, preferredLanguage: nil, preferredSourceId: nil,
            counts: WorkLoader.graphCounts(for: refs, graph: nil), sources: { _ in nil }
        )
        #expect(plans.first?.candidates.map(\.sourceId) == ["b", "a"])
        #expect(plans.first?.estimatedChapters == 140)
    }

    @Test func refsSavedBeforeLatestChapterStillDecode() throws {
        let json = #"[{"sourceId":"a","sourceName":"A","remoteUrl":"/x","title":"Obra","languages":["en"]}]"#
        let refs = UnifiedWork.refs(fromJSON: json)
        #expect(refs.count == 1)
        #expect(refs.first?.latestChapter == nil)
        #expect(WorkSourceRef.chapterNumber(from: "Cap. 352") == 352)
        #expect(WorkSourceRef.chapterNumber(from: "Chapter 12.5 - Fim") == 12.5)
        #expect(WorkSourceRef.chapterNumber(from: "2024") == nil)
    }

    // MARK: - Fonte fraca não encerra o idioma

    @Test func dedicatedSourceBeatsMultiLanguageWhenCountsAreUnknown() {
        let multi = WorkSourceRef(sourceId: "md", sourceName: "MangaDex", remoteUrl: "/m", title: "Obra", coverUrl: nil, languages: ["pt-BR", "en", "ka"])
        let dedicated = WorkSourceRef(sourceId: "nx", sourceName: "NexusToons", remoteUrl: "/n", title: "Obra", coverUrl: nil, languages: ["pt-BR"])
        let refs = [multi, dedicated]
        let plans = WorkLoader.languagePlans(
            work: work(refs), filter: .all, preferredLanguage: "pt-BR", preferredSourceId: nil,
            counts: [:], sources: { _ in nil }
        )
        #expect(plans.first { $0.language == "pt" }?.candidates.map(\.sourceId) == ["nx", "md"])
    }

    @Test func sourceFarBelowEstimateKeepsTryingReserves() {
        let a = ref("weak", languages: ["pt-BR"]), b = ref("full", languages: ["pt-BR"])
        let plan = LanguagePlan(language: "pt", candidates: [a, b], estimatedChapters: 200)
        var scheduler = LoadScheduler(plans: [plan])
        #expect(scheduler.next()?.sourceId == "weak")
        // 4 de 200: não basta, consulta a próxima.
        scheduler.complete(refId: a.id, counts: ["pt": 4])
        #expect(scheduler.statuses.first?.resolved == false)
        #expect(scheduler.next()?.sourceId == "full")
        scheduler.complete(refId: b.id, counts: ["pt": 198])
        #expect(scheduler.statuses.first?.resolved == true)
    }

    @Test func partialDeliveryCountsWhenReservesRunOut() {
        let a = ref("weak", languages: ["pt-BR"]), b = ref("dead", languages: ["pt-BR"])
        let plan = LanguagePlan(language: "pt", candidates: [a, b], estimatedChapters: 200)
        var scheduler = LoadScheduler(plans: [plan])
        _ = scheduler.next()
        scheduler.complete(refId: a.id, counts: ["pt": 4])
        _ = scheduler.next()
        scheduler.complete(refId: b.id, counts: [:])
        let status = scheduler.statuses.first
        #expect(status?.resolved == true)
        #expect(status?.exhausted == false)
    }
}
