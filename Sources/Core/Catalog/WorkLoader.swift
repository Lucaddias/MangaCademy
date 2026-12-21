import Foundation

/// O que já se sabe de uma obra unificada depois de carregar parte (ou todas) as suas fontes.
/// Só dados, sem rede: o `WorkLoader` alimenta, e o detalhe, a atualização da biblioteca e os
/// downloads leem.
public struct WorkLoadState: Sendable {
    public struct DeferredChapterList: Sendable {
        /// Referência ("fonte:obra") consultada.
        public let refId: String
        public let summary: SourceChapterSummary
    }

    public private(set) var work: UnifiedWork
    /// Capítulos de todas as fontes, já com fonte, obra e idioma preenchidos.
    public private(set) var chapters: [SourceChapterItem] = []
    public private(set) var failures: [String] = []
    /// Fontes que pediram verificação anti-bot (Cloudflare).
    public private(set) var blockedRefs: [WorkSourceRef] = []
    /// Referências ("fonte:obra") que trouxeram só os capítulos mais recentes.
    public private(set) var partialRefs: Set<String> = []
    /// Obra sem lista salva cuja lista completa ficou para quando for usada: só o total é conhecido.
    public private(set) var deferredList: DeferredChapterList?
    /// Plano de cada idioma (chave = raiz do idioma, "all" para referências sem idioma conhecido):
    /// estimativa de capítulos do grafo, fonte principal e reservas.
    public private(set) var languageStatus: [String: LanguageSourceStatus] = [:]
    private var details: [(language: String, detail: SourceMangaDetail)] = []

    public init(work: UnifiedWork) {
        self.work = work
    }

    /// Fontes que já responderam.
    public var loadedSourceCount: Int { details.count }

    /// Fontes distintas conhecidas da obra (inclusive as que o grafo acrescentou e ainda não foram consultadas).
    public var knownSourceCount: Int { Set(work.refs.map(\.sourceId)).count }

    /// Capítulos que o inventário estima para o idioma (comparado pela raiz).
    public func estimatedChapters(language: String) -> Double? {
        languageStatus[LanguageCode.base(language)]?.estimatedChapters
    }

    public mutating func setLanguageStatus(_ status: LanguageSourceStatus) {
        languageStatus[status.language] = status
    }

    public mutating func merge(ref: WorkSourceRef, altTitles: [String]) {
        work.merge(ref: ref, altTitles: altTitles)
    }

    /// Resultado de uma fonte. `sourceLanguage` é o idioma da fonte ("all" se for multi-idioma).
    public mutating func add(ref: WorkSourceRef, sourceLanguage: String, detail: SourceMangaDetail, chapters list: [SourceChapterItem]) {
        let normalized = Self.normalize(list, ref: ref, sourceLanguage: sourceLanguage)
        chapters += normalized
        work.addLanguages(Array(Set(normalized.compactMap(\.language))).sorted())
        details.append((sourceLanguage, detail))
        if work.coverUrl == nil, let cover = detail.coverUrl {
            work.coverUrl = cover
            work.coverSourceId = ref.sourceId
        }
    }

    /// Só a lista de capítulos de uma fonte (atualização da biblioteca sem a página da obra).
    /// `partial` = só os mais recentes: a ordem precisa ser alinhada aos capítulos já salvos.
    public mutating func addChapters(ref: WorkSourceRef, sourceLanguage: String, chapters list: [SourceChapterItem], partial: Bool = false) {
        let normalized = Self.normalize(list, ref: ref, sourceLanguage: sourceLanguage)
        chapters += normalized
        work.addLanguages(Array(Set(normalized.compactMap(\.language))).sorted())
        if partial { partialRefs.insert(ref.id) }
    }

    public mutating func deferList(ref: WorkSourceRef, summary: SourceChapterSummary) {
        deferredList = DeferredChapterList(refId: ref.id, summary: summary)
    }

    public mutating func addFailure(_ message: String) {
        failures.append(message)
    }

    public mutating func addBlocked(_ ref: WorkSourceRef) {
        blockedRefs.append(ref)
    }

    /// Completa nos capítulos a fonte, a obra e o idioma (quando a fonte não informa).
    public static func normalize(_ chapters: [SourceChapterItem], ref: WorkSourceRef, sourceLanguage: String) -> [SourceChapterItem] {
        let fallbackLanguage = sourceLanguage == "all" ? nil : sourceLanguage
        return chapters.map { item in
            var c = item
            if c.sourceId.isEmpty { c.sourceId = ref.sourceId }
            if c.mangaRemoteUrl.isEmpty { c.mangaRemoteUrl = ref.remoteUrl }
            if c.language == nil { c.language = fallbackLanguage }
            return c
        }
    }

    /// Capítulos agrupados por idioma, sem repetição.
    public var chaptersByLanguage: [String: [SourceChapterItem]] {
        SourceAggregator.shared.chaptersByLanguage(chapters)
    }

    /// Tags de todas as fontes, sem repetição (sem limite, para o filtro adulto ver todas).
    public var allGenres: [String] {
        var genres: [String] = []
        for entry in rankedDetails(filter: .all) {
            for genre in entry.genres where !genres.contains(where: { $0.caseInsensitiveCompare(genre) == .orderedSame }) {
                genres.append(genre)
            }
        }
        return genres
    }

    /// Alguma fonte marcou a obra como conteúdo adulto.
    public var isAdult: Bool {
        work.isAdult || ContentFilter.isAdult(genres: allGenres)
    }

    /// Junta os dados das fontes: prefere a fonte no idioma do filtro e com sinopse,
    /// e completa autor, artista, status e tags com as outras.
    public func mergedDetail(filter: LanguageFilter) -> SourceMangaDetail? {
        let ranked = rankedDetails(filter: filter)
        guard let best = ranked.first else { return nil }
        var genres: [String] = []
        for entry in ranked {
            for genre in entry.genres where !genres.contains(where: { $0.caseInsensitiveCompare(genre) == .orderedSame }) {
                genres.append(genre)
            }
        }
        return SourceMangaDetail(
            remoteUrl: best.remoteUrl,
            title: best.title,
            author: ranked.lazy.compactMap(\.author).first(where: { !$0.isEmpty }),
            artist: ranked.lazy.compactMap(\.artist).first(where: { !$0.isEmpty }),
            description: ranked.lazy.compactMap(\.description).first(where: { !$0.isEmpty }),
            genres: Array(genres.prefix(15)),
            status: ranked.first(where: { $0.status != 0 })?.status ?? 0,
            coverUrl: best.coverUrl
        )
    }

    private func rankedDetails(filter: LanguageFilter) -> [SourceMangaDetail] {
        details.enumerated().sorted { a, b in
            let la = filter.matches(a.element.language) || a.element.language == "all" ? 0 : 1
            let lb = filter.matches(b.element.language) || b.element.language == "all" ? 0 : 1
            if la != lb { return la < lb }
            let da = (a.element.detail.description?.isEmpty ?? true) ? 1 : 0
            let db = (b.element.detail.description?.isEmpty ?? true) ? 1 : 0
            if da != db { return da < db }
            return a.offset < b.offset
        }.map(\.element.detail)
    }
}


/// Fontes candidatas de um idioma, da principal para as reservas.
public struct LanguagePlan: Sendable, Equatable {
    /// Raiz do idioma ("pt", "en"...) ou "all" para referências sem idioma conhecido.
    public let language: String
    public let candidates: [WorkSourceRef]
    /// Maior número de capítulo que o grafo conhece no idioma.
    public let estimatedChapters: Double?
}

/// O que a interface sabe do plano de um idioma.
public struct LanguageSourceStatus: Sendable, Equatable {
    public let language: String
    public let estimatedChapters: Double?
    /// Fonte que entregou os capítulos do idioma ou que está sendo consultada agora.
    public var currentRefId: String?
    /// Fontes do idioma ainda não consultadas, na ordem em que seriam usadas.
    public var reserveRefIds: [String]
    /// Alguma fonte do idioma já entregou capítulos.
    public var resolved: Bool
    /// O idioma já foi pedido (só idiomas ativos vão à rede; os outros esperam o toque na aba).
    public var active: Bool = true
    /// Todas as fontes do idioma foram tentadas sem capítulos.
    public var exhausted: Bool = false
}

/// Carrega uma obra unificada, uma fonte por idioma (sem UI).
///
/// Para cada idioma, a fonte principal é a que o grafo do inventário diz ter mais capítulos (a
/// fonte preferida do usuário vem antes). Só ela é consultada; se falhar, for bloqueada, estiver
/// indisponível ou vier sem capítulos naquele idioma, a próxima do mesmo idioma entra no lugar.
/// Quando a obra está no grafo, as fontes que faltam são acrescentadas antes (como reservas ou
/// principais de outros idiomas) e a busca extra no MangaDex não é feita.
///
/// Referências multi-idioma (ex.: MangaDex, fonte "all") entram como candidatas em cada idioma
/// que anunciam, e sem idioma conhecido formam o grupo "all". Uma ida à rede serve a todos esses
/// idiomas: o resultado resolve cada idioma em que trouxe capítulos. Capítulos de outros idiomas
/// que ela trouxer também aparecem, mas não cancelam a principal daquele idioma (que pode ter
/// muito mais capítulos).
///
/// Não é preso à MainActor: a rede e o parsing rodam fora da thread principal, e o estado só é
/// mesclado pela própria tarefa que chamou `load()`. A interface recebe um instantâneo imutável
/// pelo `onUpdate`, já na MainActor.
public final class WorkLoader {
    public typealias SourceLookup = @Sendable (String) -> MangaSource?
    public typealias GraphProvider = @Sendable () async -> WorkGraph?
    /// Capítulos estimados pelo grafo: referência ("fonte:obra") → raiz do idioma → último capítulo.
    typealias GraphCounts = [String: [String: Double]]

    public private(set) var state: WorkLoadState
    /// Fontes sendo consultadas agora.
    public private(set) var pendingSources = 0
    /// Referências pedidas à rede nesta carga, na ordem (sem a busca no MangaDex).
    public private(set) var requestedRefIds: [String] = []
    /// A busca por título no MangaDex foi feita.
    public private(set) var didLookupOtherLanguages = false
    /// Chamado após cada fonte responder ou falhar, na MainActor.
    public var onUpdate: (@MainActor (WorkLoadState, Int) -> Void)?

    private let filter: LanguageFilter
    /// Procura a obra também no MangaDex quando o grafo não a conhece.
    private let lookupOtherLanguages: Bool
    /// Limita a consulta às fontes deste idioma (nil = todos).
    private let preferredLanguage: String?
    /// Idiomas consultados antes dos outros (além do preferido e dos do filtro).
    private let priorityLanguages: [String]
    /// Fonte preferida pelo usuário: principal em todo idioma em que aparece.
    private let preferredSourceId: String?
    /// Teto de fontes consultadas por obra (nil = sem teto).
    private let maxRefs: Int?
    /// Referências que o usuário separou da obra: o grafo não as acrescenta de novo.
    private let excludedRefIds: Set<String>
    /// Fontes escondidas pelo usuário: os capítulos delas não aparecem, então não valem como principal.
    private let excludedSourceIds: Set<String>
    private let graphProvider: GraphProvider
    private let sources: SourceLookup
    /// Só o primeiro idioma do plano vai à rede; os outros esperam `loadLanguage(_:)`.
    private let lazyLanguages: Bool
    private var scheduler: LoadScheduler?
    private static let maxConcurrentSources = 6

    public init(
        work: UnifiedWork,
        filter: LanguageFilter,
        lookupOtherLanguages: Bool = true,
        preferredLanguage: String? = nil,
        priorityLanguages: [String] = [],
        preferredSourceId: String? = nil,
        maxRefs: Int? = nil,
        excludedRefIds: Set<String> = [],
        excludedSourceIds: Set<String> = [],
        lazyLanguages: Bool = false,
        graph: @escaping GraphProvider = { await WorkGraph.shared() },
        sources: @escaping SourceLookup = { SourceRouter.shared.getSource(id: $0) }
    ) {
        self.lazyLanguages = lazyLanguages
        self.state = WorkLoadState(work: work)
        self.filter = filter
        self.lookupOtherLanguages = lookupOtherLanguages
        self.preferredLanguage = preferredLanguage
        self.priorityLanguages = priorityLanguages
        self.preferredSourceId = preferredSourceId
        self.maxRefs = maxRefs
        self.excludedRefIds = excludedRefIds
        self.excludedSourceIds = excludedSourceIds
        self.graphProvider = graph
        self.sources = sources
    }

    // MARK: - Grafo

    /// Obra do grafo que contém alguma referência da obra (a primeira encontrada).
    static func graphWork(for work: UnifiedWork, graph: WorkGraph?) -> GraphWork? {
        guard let graph else { return nil }
        for ref in work.refs {
            if let found = graph.work(forRefId: ref.id) { return found }
        }
        return nil
    }

    /// Referências do grafo que a obra ainda não tem, prontas para mesclar. Ficam de fora as já
    /// conhecidas, as que o usuário separou e as de fontes que o app não carrega (removidas do
    /// catálogo ou +18: o `SourceRouter` nunca registra fonte marcada como adulta).
    static func missingRefs(
        of work: UnifiedWork,
        in graphWork: GraphWork,
        excludedRefIds: Set<String>,
        sources: SourceLookup
    ) -> [WorkSourceRef] {
        var known = Set(work.refs.map(\.id)).union(excludedRefIds)
        var refs: [WorkSourceRef] = []
        for graphRef in graphWork.refs where known.insert(graphRef.refId).inserted {
            guard let source = sources(graphRef.sourceId),
                  SourceRouter.shared.definition(for: graphRef.sourceId)?.isNsfw != true else { continue }
            refs.append(WorkSourceRef(
                sourceId: graphRef.sourceId,
                sourceName: source.name,
                remoteUrl: graphRef.remoteUrl,
                title: work.title,
                coverUrl: nil,
                languages: [graphRef.language]
            ))
        }
        return refs
    }

    /// Contagem de capítulos de cada referência, por raiz de idioma: a do grafo do inventário e,
    /// para as que ele não conhece, o último capítulo que a listagem da fonte mostrou.
    static func graphCounts(for refs: [WorkSourceRef], graph: WorkGraph?) -> GraphCounts {
        var counts: GraphCounts = [:]
        var cache: [Int: GraphWork] = [:]
        for ref in refs {
            let found = graph.flatMap { graph in
                cache.values.first { $0.refs.contains { $0.refId == ref.id } } ?? graph.work(forRefId: ref.id)
            }
            guard let found else {
                if let latest = ref.latestChapter {
                    for language in ref.languages where language != "all" {
                        counts[ref.id, default: [:]][LanguageCode.base(language)] = latest
                    }
                }
                continue
            }
            cache[found.id] = found
            for graphRef in found.refs where graphRef.refId == ref.id {
                guard let chapters = graphRef.chapters else { continue }
                let base = LanguageCode.base(graphRef.language)
                counts[ref.id, default: [:]][base] = max(counts[ref.id]?[base] ?? 0, chapters)
            }
        }
        return counts
    }

    // MARK: - Plano

    /// Idiomas que a referência entrega, pela raiz; "all" quando não se sabe.
    static func languageBases(of ref: WorkSourceRef, sources: SourceLookup) -> [String] {
        var languages = ref.languages
        if languages.isEmpty { languages = [sources(ref.sourceId)?.language ?? "all"] }
        var bases: [String] = []
        for language in languages {
            let base = language == "all" ? "all" : LanguageCode.base(language)
            if !bases.contains(base) { bases.append(base) }
        }
        return bases.contains("all") ? ["all"] : bases
    }

    /// Ordem de candidatas dentro de um idioma: fonte preferida, mais capítulos no grafo,
    /// desconhecidas depois; desempate pela referência principal da obra e pelo nome da fonte.
    static func candidateOrder(
        _ a: WorkSourceRef,
        _ b: WorkSourceRef,
        countA: Double?,
        countB: Double?,
        workId: String,
        preferredSourceId: String?,
        dedicatedFirst: Bool = false
    ) -> Bool {
        if let preferredSourceId {
            let pa = a.sourceId == preferredSourceId, pb = b.sourceId == preferredSourceId
            if pa != pb { return pa }
        }
        switch (countA, countB) {
        case let (x?, y?) where x != y: return x > y
        case (_?, nil): return true
        case (nil, _?): return false
        default: break
        }
        // Detalhe, sem contagem: a fonte dedicada ao idioma vem antes da multi-idioma, que costuma
        // ter só parte dos capítulos de cada idioma (ex.: MangaDex com 4 capítulos em pt-BR), mesmo
        // quando a multi-idioma é a referência principal da obra.
        let aDedicated = a.languages.count == 1, bDedicated = b.languages.count == 1
        if dedicatedFirst, countA == nil, aDedicated != bDedicated { return aDedicated }
        let aPrimary = a.id == workId, bPrimary = b.id == workId
        if aPrimary != bPrimary { return aPrimary }
        if a.sourceName != b.sourceName { return a.sourceName < b.sourceName }
        return a.id < b.id
    }

    /// Agrupa as referências por idioma e ordena candidatas e idiomas.
    ///
    /// Idiomas: o preferido, depois `priorityLanguages` e os do filtro, depois o que o grafo diz
    /// ter mais capítulos. Com `preferredLanguage`, só o idioma dele (e o grupo "all") entra, como
    /// antes; se a obra não tem esse idioma, entram todos.
    static func languagePlans(
        work: UnifiedWork,
        filter: LanguageFilter,
        preferredLanguage: String?,
        priorityLanguages: [String] = [],
        preferredSourceId: String?,
        excludedRefIds: Set<String> = [],
        excludedSourceIds: Set<String> = [],
        counts: GraphCounts,
        sources: SourceLookup
    ) -> [LanguagePlan] {
        var groups: [String: [WorkSourceRef]] = [:]
        var order: [String] = []
        for ref in work.refs where !excludedRefIds.contains(ref.id) && !excludedSourceIds.contains(ref.sourceId) {
            for base in languageBases(of: ref, sources: sources) {
                if groups[base] == nil { order.append(base) }
                groups[base, default: []].append(ref)
            }
        }
        var plans = order.map { base -> LanguagePlan in
            let candidates = groups[base, default: []].sorted { a, b in
                candidateOrder(a, b, countA: counts[a.id]?[base], countB: counts[b.id]?[base],
                               workId: work.id, preferredSourceId: preferredSourceId, dedicatedFirst: true)
            }
            return LanguagePlan(
                language: base,
                candidates: candidates,
                estimatedChapters: candidates.compactMap { counts[$0.id]?[base] }.max()
            )
        }
        if let preferredLanguage {
            let preferredBase = LanguageCode.base(preferredLanguage)
            let matching = plans.filter { $0.language == preferredBase || $0.language == "all" }
            if !matching.isEmpty { plans = matching }
        }
        let priority = ([preferredLanguage].compactMap { $0 } + priorityLanguages + filter.preferredLanguages)
            .map(LanguageCode.base)
        func rank(_ plan: LanguagePlan) -> Int {
            if let index = priority.firstIndex(of: plan.language) { return index }
            // Sem idioma conhecido pode ser qualquer um, inclusive o do filtro.
            return plan.language == "all" ? priority.count : priority.count + 1
        }
        return plans.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            if ra != rb { return ra < rb }
            let ea = a.element.estimatedChapters ?? -1, eb = b.element.estimatedChapters ?? -1
            if ea != eb { return ea > eb }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Fontes que a atualização da biblioteca tenta, na ordem: idioma preferido da obra, fonte
    /// preferida, mais capítulos no grafo (desconhecidas depois), referência principal, nome.
    /// A atualização consulta uma por vez e só passa para a próxima se a anterior falhar ou vier
    /// vazia (`LibraryChapterRefresh`).
    static func refsToLoad(
        work: UnifiedWork,
        filter: LanguageFilter,
        preferredLanguage: String?,
        preferredSourceId: String? = nil,
        maxRefs: Int?,
        graph: WorkGraph? = nil,
        sources: SourceLookup = { SourceRouter.shared.getSource(id: $0) }
    ) -> [WorkSourceRef] {
        let counts = graphCounts(for: work.refs, graph: graph)
        let preferredBase = preferredLanguage.map(LanguageCode.base)
        func matchesPreferred(_ ref: WorkSourceRef) -> Bool {
            guard let preferredBase else { return false }
            return languageBases(of: ref, sources: sources).contains { $0 == "all" || $0 == preferredBase }
        }
        func rank(_ ref: WorkSourceRef) -> Int {
            if matchesPreferred(ref) { return 0 }
            let matchesFilter = languageBases(of: ref, sources: sources).contains { $0 == "all" || filter.matches($0) }
            return matchesFilter ? 1 : 2
        }
        func count(_ ref: WorkSourceRef) -> Double? {
            guard let byLanguage = counts[ref.id] else { return nil }
            if let preferredBase { return byLanguage[preferredBase] }
            return byLanguage.values.max()
        }
        let sorted = work.refs.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            return candidateOrder(a, b, countA: count(a), countB: count(b), workId: work.id, preferredSourceId: preferredSourceId)
        }
        var refs = sorted
        if preferredLanguage != nil {
            let matching = sorted.filter(matchesPreferred)
            if !matching.isEmpty { refs = matching }
        }
        if let maxRefs { refs = Array(refs.prefix(maxRefs)) }
        return refs
    }

    // MARK: - Carga

    /// Enriquece a obra pelo grafo, monta o plano por idioma e consulta a principal de cada idioma
    /// (no máximo 6 ao mesmo tempo), passando para a reserva quando a principal não serve.
    public func load() async {
        let graph = await graphProvider()
        let graphWork = Self.graphWork(for: state.work, graph: graph)
        if let graphWork {
            for ref in Self.missingRefs(of: state.work, in: graphWork, excludedRefIds: excludedRefIds, sources: sources) {
                state.merge(ref: ref, altTitles: [])
            }
        }
        let plans = Self.languagePlans(
            work: state.work,
            filter: filter,
            preferredLanguage: preferredLanguage,
            priorityLanguages: priorityLanguages,
            preferredSourceId: preferredSourceId,
            excludedRefIds: excludedRefIds,
            excludedSourceIds: excludedSourceIds,
            counts: Self.graphCounts(for: state.work.refs, graph: graph),
            sources: sources
        )
        // "all" (fonte sem idioma conhecido) não tem aba: vai junto com o idioma inicial.
        let active: Set<String>? = lazyLanguages ? Set(plans.prefix(1).map(\.language) + ["all"]) : nil
        scheduler = LoadScheduler(plans: plans, maxRefs: maxRefs, activeLanguages: active)
        updateStatuses()

        let existingRefs = state.work.refs
        let titleKeys = state.work.titleKeys
        let titles = [state.work.title] + existingRefs.map(\.title)
        let sources = self.sources
        // O grafo já lista o MangaDex quando a obra existe lá: a busca por título só serve
        // para obras que o inventário não conhece.
        let lookup = lookupOtherLanguages && graphWork == nil && !existingRefs.contains(where: { $0.sourceId == "mangadex" })
        if lookup { didLookupOtherLanguages = true }
        var extra: (@Sendable () async -> SourceOutcome)?
        if lookup {
            extra = { @Sendable in
                await Self.lookupMultiLanguage(sourceId: "mangadex", titles: titles, titleKeys: titleKeys, sources: sources)
            }
        }
        await pump(extra: extra)
    }

    /// Carrega um idioma que ficou esperando (toque na aba): a principal dele e, se falhar, as
    /// reservas. Deve ser chamado depois de `load()` terminar, nunca ao mesmo tempo.
    public func loadLanguage(_ language: String) async {
        let base = language == "all" ? "all" : LanguageCode.base(language)
        guard scheduler?.activate(base) == true else { return }
        updateStatuses()
        await pump(extra: nil)
    }

    /// Consulta o que o agendador liberar (no máximo 6 ao mesmo tempo) até não sobrar nada.
    private func pump(extra: (@Sendable () async -> SourceOutcome)?) async {
        let sources = self.sources
        await withTaskGroup(of: SourceOutcome.self) { group in
            if let extra {
                pendingSources += 1
                group.addTask { await extra() }
            }
            var inFlight = 0
            var inFlightIds = Set<String>()
            for ref in takeReady(limit: Self.maxConcurrentSources) {
                inFlight += 1
                inFlightIds.insert(ref.id)
                group.addTask { await Self.fetch(ref, sources: sources) }
            }
            if inFlight == 0, extra == nil, scheduler?.activateNextIfStalled() == true {
                for ref in takeReady(limit: Self.maxConcurrentSources) {
                    inFlight += 1
                    inFlightIds.insert(ref.id)
                    group.addTask { await Self.fetch(ref, sources: sources) }
                }
            }
            updateStatuses()
            await publish()

            while let outcome = await group.next() {
                pendingSources = max(0, pendingSources - 1)
                apply(outcome)
                if outcome.planned, let ref = outcome.ref {
                    inFlight -= 1
                    inFlightIds.remove(ref.id)
                    scheduler?.complete(refId: ref.id, counts: Self.deliveredCounts(outcome, ref: ref))
                }
                if Task.isCancelled {
                    group.cancelAll()
                    // Cancelada no meio: as consultas em voo voltam para a fila, para um
                    // `loadLanguage` seguinte não deixar o idioma pendente para sempre.
                    scheduler?.requeue(inFlightIds)
                    break
                }
                if inFlight == 0, scheduler?.hasQueued == false {
                    _ = scheduler?.activateNextIfStalled()
                }
                for ref in takeReady(limit: Self.maxConcurrentSources - inFlight) {
                    inFlight += 1
                    inFlightIds.insert(ref.id)
                    group.addTask { await Self.fetch(ref, sources: sources) }
                }
                updateStatuses()
                await publish()
            }
        }
        await publish()
    }

    /// Tira do agendador até `limit` referências prontas e as conta como pendentes.
    private func takeReady(limit: Int) -> [WorkSourceRef] {
        var refs: [WorkSourceRef] = []
        while refs.count < limit, let ref = scheduler?.next() {
            refs.append(ref)
            pendingSources += 1
            requestedRefIds.append(ref.id)
        }
        return refs
    }

    /// Capítulos entregues por raiz de idioma ("all" = capítulo sem idioma).
    private static func deliveredCounts(_ outcome: SourceOutcome, ref: WorkSourceRef) -> [String: Int] {
        guard outcome.detail != nil else { return [:] }
        let normalized = WorkLoadState.normalize(outcome.chapters, ref: ref, sourceLanguage: outcome.sourceLanguage)
        var counts: [String: Int] = [:]
        for chapter in normalized { counts[chapter.language.map(LanguageCode.base) ?? "all", default: 0] += 1 }
        return counts
    }

    private func updateStatuses() {
        for status in scheduler?.statuses ?? [] { state.setLanguageStatus(status) }
    }

    // MARK: - Mesclagem (só na tarefa que chamou `load()`)

    private func apply(_ outcome: SourceOutcome) {
        guard let ref = outcome.ref else {
            if let failure = outcome.failure { state.addFailure(failure) }
            return
        }
        if let detail = outcome.detail {
            state.merge(ref: ref, altTitles: outcome.altTitles)
            state.add(
                ref: ref,
                sourceLanguage: outcome.sourceLanguage,
                detail: detail,
                chapters: outcome.chapters
            )
        } else {
            if outcome.blocked { state.addBlocked(ref) }
            if let failure = outcome.failure { state.addFailure(failure) }
        }
    }

    private func publish() async {
        guard let onUpdate else { return }
        await onUpdate(state, pendingSources)
    }

    // MARK: - Rede (fora da MainActor)

    private struct SourceOutcome: Sendable {
        let ref: WorkSourceRef?
        let sourceLanguage: String
        let detail: SourceMangaDetail?
        let chapters: [SourceChapterItem]
        let altTitles: [String]
        let failure: String?
        let blocked: Bool
        /// Veio do plano por idioma (e não da busca no MangaDex).
        var planned = true
    }

    private static func fetch(_ ref: WorkSourceRef, sources: SourceLookup) async -> SourceOutcome {
        guard let source = sources(ref.sourceId) else {
            return SourceOutcome(
                ref: ref,
                sourceLanguage: "all",
                detail: nil,
                chapters: [],
                altTitles: [],
                failure: "\(ref.sourceName): fonte indisponível",
                blocked: false
            )
        }
        do {
            let (detail, chapters) = try await source.fetchDetails(remoteUrl: ref.remoteUrl)
            return SourceOutcome(
                ref: ref,
                sourceLanguage: source.language,
                detail: detail,
                chapters: chapters,
                altTitles: detail.altTitles,
                failure: nil,
                blocked: false
            )
        } catch {
            return SourceOutcome(
                ref: ref,
                sourceLanguage: source.language,
                detail: nil,
                chapters: [],
                altTitles: [],
                failure: "\(ref.sourceName): \(error.localizedDescription)",
                blocked: isBlocked(error)
            )
        }
    }

    /// Busca a obra pelo título numa fonte multi-idioma e só aceita se algum título coincidir.
    private static func lookupMultiLanguage(
        sourceId: String,
        titles: [String],
        titleKeys: Set<String>,
        sources: SourceLookup
    ) async -> SourceOutcome {
        let empty = SourceOutcome(
            ref: nil, sourceLanguage: "all", detail: nil, chapters: [],
            altTitles: [], failure: nil, blocked: false, planned: false
        )
        guard let source = sources(sourceId) else { return empty }
        var seenQueries = Set<String>()
        var searchFailure: Error?
        for query in titles where seenQueries.insert(TitleKey.normalize(query)).inserted {
            guard query.count >= 3 else { continue }
            let page: SourceMangaPage
            do {
                page = try await source.search(query: query, page: 1)
            } catch {
                searchFailure = error
                if seenQueries.count >= 2 { break }
                continue
            }
            if let match = page.items.first(where: {
                !TitleKey.keys(for: [$0.title] + $0.altTitles).isDisjoint(with: titleKeys)
            }) {
                let ref = WorkSourceRef(
                    sourceId: match.sourceId,
                    sourceName: source.name,
                    remoteUrl: match.remoteUrl,
                    title: match.title,
                    coverUrl: match.coverUrl,
                    languages: match.languages
                )
                do {
                    let (detail, chapters) = try await source.fetchDetails(remoteUrl: match.remoteUrl)
                    return SourceOutcome(
                        ref: ref,
                        sourceLanguage: source.language,
                        detail: detail,
                        chapters: chapters,
                        altTitles: match.altTitles,
                        failure: nil,
                        blocked: false,
                        planned: false
                    )
                } catch {
                    return SourceOutcome(
                        ref: ref,
                        sourceLanguage: source.language,
                        detail: nil,
                        chapters: [],
                        altTitles: [],
                        failure: "\(source.name): \(error.localizedDescription)",
                        blocked: isBlocked(error),
                        planned: false
                    )
                }
            }
            if seenQueries.count >= 2 { break }
        }
        if let searchFailure {
            return SourceOutcome(
                ref: nil, sourceLanguage: "all", detail: nil, chapters: [],
                altTitles: [],
                failure: "Busca em \(source.name): \(searchFailure.localizedDescription)",
                blocked: false,
                planned: false
            )
        }
        return empty
    }

    private static func isBlocked(_ error: Error) -> Bool {
        if case HTTPError.blocked = error { return true }
        return false
    }
}

/// Decide qual referência consultar em seguida: a principal de cada idioma e, quando ela não
/// serve, a próxima do mesmo idioma. Uma referência vai à rede uma vez só, mesmo que seja
/// candidata em vários idiomas; a resposta vale para todos eles.
struct LoadScheduler {
    private struct Group {
        let plan: LanguagePlan
        var cursor = 0
        var resolved = false
        /// Alguma fonte entregou capítulos, mas menos que o esperado: vale se as reservas acabarem.
        var partial = false
        var active = true
    }

    private var groups: [Group]
    private var queue: [WorkSourceRef] = []
    private var requested = Set<String>()
    /// Idiomas (raiz) entregues por referência já respondida; vazio = falhou ou veio sem capítulos.
    private var results: [String: [String: Int]] = [:]
    /// Abaixo desta fração da estimativa do grafo, o idioma tenta também a próxima reserva.
    static let minimumShare = 0.5
    private let maxRefs: Int?

    /// `activeLanguages`: raízes de idioma que podem ir à rede agora (`nil` = todas). Os outros
    /// idiomas ficam no plano, com estimativa e fontes, até `activate(_:)`.
    init(plans: [LanguagePlan], maxRefs: Int? = nil, activeLanguages: Set<String>? = nil) {
        self.groups = plans.map { plan in
            var group = Group(plan: plan)
            group.active = activeLanguages?.contains(plan.language) ?? true
            return group
        }
        self.maxRefs = maxRefs
        for index in groups.indices { advance(index) }
    }

    /// Libera um idioma para ir à rede (toque na aba). Devolve `false` se ele não está no plano.
    @discardableResult
    mutating func activate(_ language: String) -> Bool {
        guard let index = groups.firstIndex(where: { $0.plan.language == language }) else { return false }
        if !groups[index].active {
            groups[index].active = true
            advance(index)
        }
        return true
    }

    /// Nenhum idioma ativo entregou capítulos e todos já esgotaram as fontes: libera o próximo
    /// idioma do plano (para a tela não ficar vazia quando o idioma inicial não funciona).
    mutating func activateNextIfStalled() -> Bool {
        let active = groups.filter(\.active)
        guard queue.isEmpty, !active.contains(where: \.resolved),
              active.allSatisfy({ $0.cursor >= $0.plan.candidates.count }),
              let index = groups.firstIndex(where: { !$0.active }) else { return false }
        groups[index].active = true
        advance(index)
        return true
    }

    var hasQueued: Bool { !queue.isEmpty }

    /// Devolve à fila referências pedidas que não chegaram a responder (carga cancelada).
    mutating func requeue(_ refIds: Set<String>) {
        guard !refIds.isEmpty else { return }
        requested.subtract(refIds)
        queue.removeAll { refIds.contains($0.id) }
        for index in groups.indices { advance(index) }
    }

    /// Próxima referência a consultar, na ordem dos idiomas.
    mutating func next() -> WorkSourceRef? {
        queue.isEmpty ? nil : queue.removeFirst()
    }

    /// Registra a resposta e, nos idiomas que esperavam por ela sem receber capítulos (ou com bem
    /// menos que o estimado), passa para a reserva.
    mutating func complete(refId: String, delivered: Set<String>) {
        complete(refId: refId, counts: Dictionary(uniqueKeysWithValues: delivered.map { ($0, Int.max) }))
    }

    mutating func complete(refId: String, counts: [String: Int]) {
        results[refId] = counts
        for index in groups.indices {
            let group = groups[index]
            guard !group.resolved, group.cursor < group.plan.candidates.count,
                  group.plan.candidates[group.cursor].id == refId else { continue }
            advance(index)
        }
    }

    var statuses: [LanguageSourceStatus] {
        groups.map { group in
            let candidates = group.plan.candidates
            let current = group.cursor < candidates.count ? candidates[group.cursor].id : nil
            let reserves = candidates.dropFirst(group.cursor + 1).map(\.id).filter { !requested.contains($0) }
            return LanguageSourceStatus(
                language: group.plan.language,
                estimatedChapters: group.plan.estimatedChapters,
                currentRefId: current,
                reserveRefIds: reserves,
                resolved: group.resolved,
                active: group.active,
                exhausted: !group.resolved && group.cursor >= candidates.count
            )
        }
    }

    private mutating func advance(_ index: Int) {
        defer {
            // Reservas esgotadas com entrega parcial: o idioma fica com o que veio.
            if groups[index].cursor >= groups[index].plan.candidates.count, groups[index].partial {
                groups[index].resolved = true
            }
        }
        while groups[index].active, !groups[index].resolved, groups[index].cursor < groups[index].plan.candidates.count {
            let ref = groups[index].plan.candidates[groups[index].cursor]
            if let delivered = results[ref.id] {
                let language = groups[index].plan.language
                let count = language == "all" ? delivered.values.reduce(0, { $0 &+ $1 }) : (delivered[language] ?? 0)
                if count > 0 {
                    // Bem abaixo do que o grafo estima (ex.: 4 de 200): mantém os capítulos e
                    // consulta também a próxima fonte do idioma.
                    let estimate = groups[index].plan.estimatedChapters ?? 0
                    let hasReserve = groups[index].cursor + 1 < groups[index].plan.candidates.count
                    if hasReserve, estimate >= 10, Double(count) < estimate * Self.minimumShare {
                        groups[index].partial = true
                        groups[index].cursor += 1
                        continue
                    }
                    groups[index].resolved = true
                    return
                }
                groups[index].cursor += 1
                continue
            }
            if !requested.contains(ref.id) {
                // Teto de fontes atingido: o idioma fica sem a reserva.
                if let maxRefs, requested.count >= maxRefs { return }
                requested.insert(ref.id)
                queue.append(ref)
            }
            return
        }
    }
}
