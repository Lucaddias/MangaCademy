import Foundation
import Observation

/// Catálogo infinito: consulta todas as fontes do catálogo próprio do filtro de idioma em rodízio,
/// página por página, unificando as obras repetidas à medida que os resultados chegam.
/// Só termina quando todas as fontes não têm mais páginas.
///
/// Antes de aparecer, cada obra nova é verificada: títulos alternativos e tags (página da obra,
/// quando a listagem não traz) e a impressão digital da capa. Assim a mesma obra com título
/// traduzido entra unificada desde o início, e obras com tag adulta são escondidas.
///
/// Em "Recentes" a ordem é a do capítulo mais novo entre todas as fontes: a primeira página de
/// cada fonte é pedida logo de início e as listas são juntadas por data (`LatestMerge`).
@MainActor
@Observable
public final class CatalogFeed {
    public enum Mode: Hashable {
        case popular
        case latest
        case search(String)
    }

    // MARK: Estado observado pela interface

    public private(set) var works: [UnifiedWork] = []
    /// Páginas de Recentes, antes dos filtros de apresentação do catálogo.
    var onLatestPage: (([SourceMangaItem]) -> Void)?
    /// Verifica dados locais antes de combinar identidades do catálogo.
    public var canMergeIdentities: (Set<String>) -> IdentityMergeDecision = { _ in .deny }
    /// Obra do grafo do inventário para uma referência ("fonte:endereço"). Usa o grafo só se
    /// ele já terminou de carregar (nunca espera por ele); injetável em testes.
    var graphKey: (String) -> String? = { WorkGraph.loaded?.work(forRefId: $0)?.key }
    public private(set) var isExhausted = false
    public private(set) var inFlight = 0
    public private(set) var totalSources = 0
    public private(set) var finishedSources = 0
    /// Fontes cuja primeira página já recebeu uma resposta ou falhou.
    public private(set) var checkedSources = 0
    public private(set) var failedSources = 0
    public private(set) var respondingSources = 0
    /// Obras aguardando verificação (duplicatas/tags) antes de aparecer.
    public private(set) var verifyingCount = 0
    /// Obras escondidas pelo filtro de tag adulta.
    public private(set) var blockedCount = 0
    /// Itens unidos direto pelo grafo, sem abrir a página da obra nem baixar a capa.
    public private(set) var graphShortcuts = 0
    public private(set) var mode: Mode = .popular
    public private(set) var filter: LanguageFilter = .all
    /// Fonte única escolhida no Explorar; `nil` = todas as fontes do filtro.
    public private(set) var sourceId: String?
    /// Tags escolhidas (chaves de `GenreTags`): só aparecem obras com todas elas.
    public private(set) var tagFilter: Set<String> = []
    /// Todos os gêneros fixos e depois as tags das obras já carregadas, das mais comuns para as menos comuns.
    public private(set) var availableTags = GenreTags.counts([], includeAllGenres: true)
    /// Obras carregadas antes do filtro de tags.
    public private(set) var loadedCount = 0
    public private(set) var isRefreshing = false
    public private(set) var popularSourceName: String?

    public var isLoading: Bool { inFlight > 0 || verifyingCount > 0 }
    /// Diagnóstico: motivo de cada fusão sem título idêntico, por referência.
    public var fuzzyReasons: [String: String] { merger.fuzzyReasons }
    public var isInitialLoading: Bool { works.isEmpty && !isExhausted }

    // MARK: Paginação por fonte

    private final class Cursor {
        let source: MangaSource
        var nextPage = 1
        var seen = Set<String>()
        var failures = 0
        var produced = 0
        var consecutiveEmptyPages = 0

        init(source: MangaSource) { self.source = source }
    }

    private struct Pending {
        let item: SourceMangaItem
        let source: MangaSource
        let key: String
        let searchRank: Int
        /// Impressão digital já conhecida (cache de metadados).
        var coverHash: UInt64? = nil
        /// Já verificada (cache de metadados): só falta a capa para decidir uma fusão.
        var fromCache = false
    }

    /// Capa a baixar para a impressão digital: do próprio item (`refId == nil`) ou de uma obra
    /// candidata a fusão que ainda não tinha a sua.
    private struct CoverJob: Sendable {
        let refId: String?
        let sourceId: String
        let url: String
        let referer: String?
    }

    private var merger = WorkMerger()
    private var queue: [Cursor] = []
    private var queueHead = 0
    private var generation = 0
    private var pageTasks: [UUID: Task<Void, Never>] = [:]
    private var enrichmentTasks: [UUID: Task<Void, Never>] = [:]
    private var publishTask: Task<Void, Never>?
    /// Modo do cache HTTP de quem reiniciou o feed (puxar para atualizar = `.revalidate`).
    /// As páginas são buscadas em tarefas próprias, que não herdam o valor sozinhas.
    private var cacheMode: HTTPCacheMode = .normal
    private let injectedSources: [MangaSource]?
    private let pageCache: CatalogPageCache?
    /// Referências cuja capa já foi tentada nesta carga (não tenta de novo se falhar).
    private var hashTried = Set<String>()
    private var targetCount = 0
    private var popularPositions: [String: Int] = [:]
    private var popularSourceOrder: [String: Int] = [:]
    private var popularSourceCounts: [String: Int] = [:]
    private var preservesPopularOrder = false

    // MARK: Recentes

    private var latestMerge = LatestMerge()
    /// Fontes com mais páginas esperando a vez (só pedem a próxima quando ela pode ter algo mais novo).
    private var idleLatest: [String: Cursor] = [:]
    private var sourcesById: [String: MangaSource] = [:]
    /// Data usada na ordem de cada referência mostrada (obra unificada = a mais nova delas).
    private var latestSortDate: [String: Date] = [:]
    /// Item mais antigo já mostrado: o que chegar mais novo que ele entra na lista na hora.
    private var oldestShown: Date?

    // MARK: Verificação

    private var pending: [Pending] = []
    /// Itens com o mesmo título de um que já está em verificação esperam por ele
    /// (depois entram direto, sem abrir a página da obra de novo).
    private var waitingByKey: [String: [Pending]] = [:]
    private var waitingCount = 0
    private var verifyingKeys = Set<String>()
    private var enrichInFlight = 0
    private var enrichBySource: [String: Int] = [:]
    private var publishScheduled = false

    private let initialTarget = 60
    private let pageStep = 45
    private let prefetchDistance = 15
    private let maxConcurrent = 8
    private let maxConcurrentLatest = 12
    private let initialRecentPreview = 12
    private let maxEnrich = 16
    private let maxEnrichPerSource = 4
    /// Novas páginas só são pedidas enquanto a fila de enriquecimento estiver abaixo deste valor.
    /// Respostas já em voo podem ultrapassar o limite por até oito páginas.
    private let maxEnrichmentBacklog = 96
    private let metadataTimeout: Double = 12

    public init() {
        injectedSources = nil
        pageCache = .shared
    }

    /// Permite exercitar o agendamento com fontes controladas em testes.
    init(testSources: [MangaSource], pageCache: CatalogPageCache? = nil) {
        injectedSources = testSources
        self.pageCache = pageCache
    }

    /// Reinicia o feed (troca de filtro, modo, busca ou fonte).
    /// `refresh`: pede tudo de novo às fontes, sem as páginas guardadas há pouco.
    public func reset(filter: LanguageFilter, mode: Mode, sourceId: String? = nil) {
        reset(filter: filter, mode: mode, sourceId: sourceId, refresh: false, keepingResults: false)
    }

    public func reset(filter: LanguageFilter, mode: Mode, sourceId: String? = nil, refresh: Bool) {
        reset(filter: filter, mode: mode, sourceId: sourceId, refresh: refresh, keepingResults: false)
    }

    /// Puxar para atualizar: mantém a grade visível enquanto revalida as fontes.
    public func refresh() {
        guard !isRefreshing else { return }
        reset(filter: filter, mode: mode, sourceId: sourceId, refresh: true, keepingResults: !works.isEmpty)
    }

    private func reset(filter: LanguageFilter, mode: Mode, sourceId: String?, refresh: Bool, keepingResults: Bool) {
        pageTasks.values.forEach { $0.cancel() }
        pageTasks.removeAll()
        enrichmentTasks.values.forEach { $0.cancel() }
        enrichmentTasks.removeAll()
        publishTask?.cancel()
        publishTask = nil
        generation += 1
        cacheMode = refresh ? .revalidate : HTTPClient.cacheMode
        self.filter = filter
        self.sourceId = sourceId
        self.mode = mode
        // O grafo leva ~2 s para carregar fora da thread principal; começa já para as próximas
        // páginas (e buscas) usarem a chave da obra entre fontes.
        if injectedSources == nil { WorkGraph.preload() }
        merger = WorkMerger(canMergeIdentities: canMergeIdentities, graphKey: graphKey)
        if !keepingResults { works = [] }
        isRefreshing = keepingResults
        preservesPopularOrder = keepingResults && mode == .popular
        popularPositions = [:]
        isExhausted = false
        inFlight = 0
        finishedSources = 0
        checkedSources = 0
        failedSources = 0
        respondingSources = 0
        verifyingCount = 0
        blockedCount = 0
        graphShortcuts = 0
        pending = []
        waitingByKey = [:]
        waitingCount = 0
        verifyingKeys = []
        enrichInFlight = 0
        enrichBySource = [:]
        hashTried = []
        publishScheduled = false
        targetCount = initialTarget
        latestMerge = LatestMerge()
        idleLatest = [:]
        latestSortDate = [:]
        oldestShown = nil
        if !keepingResults {
            availableTags = GenreTags.counts([], includeAllGenres: true)
            loadedCount = 0
        }
        matchingCount = 0

        var sources = injectedSources ?? SourceRouter.shared.catalogSources(for: filter)
        if let sourceId {
            sources = sources.filter { $0.id == sourceId }
        } else if mode == .popular {
            // Ranking intercalado das fontes nativas (NexusToons em pt-BR, MangaDex, Asura em inglês).
            let preferred = ["nexustoons", "mangadex", "asurascans"]
            let rankingSources = preferred.compactMap { id in sources.first { $0.id == id } }
            if !rankingSources.isEmpty {
                sources = rankingSources
            } else if injectedSources == nil {
                sources = sources.min { $0.id < $1.id }.map { [$0] } ?? []
            }
        }
        popularSourceOrder = Dictionary(sources.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        popularSourceCounts = [:]
        popularSourceName = mode == .popular && !sources.isEmpty
            ? ListFormatter.localizedString(byJoining: sources.map(\.name))
            : nil
        sourcesById = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if refresh { pageCache?.invalidate(sourceIds: Set(sources.map(\.id)), mode: mode, filter: filter) }
        queue = sources.map(Cursor.init)
        queueHead = 0
        totalSources = queue.count
        pump()
        if isExhausted { isRefreshing = false }
    }

    /// Chamado quando uma obra aparece na tela; pede mais páginas perto do fim da lista.
    public func onAppear(of work: UnifiedWork) {
        guard !isExhausted else { return }
        guard let index = works.lastIndex(where: { $0.id == work.id }) else { return }
        if index >= works.count - prefetchDistance {
            requestMore()
        }
    }

    /// Pede mais obras (rolagem chegou perto do fim ou o usuário tocou em "carregar mais").
    public func requestMore() {
        targetCount = max(targetCount, visibleCount + pageStep)
        pump()
    }

    /// Troca as tags sem recarregar: filtra o que já veio e busca mais até ter obras suficientes.
    public func setTagFilter(_ tags: Set<String>) {
        guard tags != tagFilter else { return }
        tagFilter = tags
        targetCount = initialTarget
        publish()
        pump()
    }

    public func retry() {
        reset(filter: filter, mode: mode, sourceId: sourceId, refresh: true)
    }

    // MARK: - Motor

    private var pendingCount: Int { queue.count - queueHead }
    private var unverifiedCount: Int { pending.count + enrichInFlight + waitingCount }
    /// Obras que já aparecem (ou vão aparecer na próxima publicação).
    /// Com tags escolhidas, só as que têm as tags (contadas na última publicação).
    private var visibleCount: Int {
        tagFilter.isEmpty ? merger.works.count - merger.adultCount : matchingCount
    }
    private var matchingCount = 0

    private var needsMore: Bool { visibleCount + unverifiedCount < targetCount }

    /// Em Populares só se verifica o que falta para a meta: o resto da página espera a rolagem
    /// (cada verificação pode abrir a página da obra e baixar a capa). Busca mostra todos os
    /// resultados da primeira página e Recentes já entra aos poucos pelo merge por data.
    private var enrichmentBudget: Int {
        guard mode == .popular else { return .max }
        return targetCount - visibleCount - enrichInFlight
    }

    /// Itens realmente em verificação (os que esperam a rolagem não contam como carregando).
    private var activeVerifyingCount: Int {
        enrichmentBudget > 0 ? unverifiedCount : enrichInFlight
    }

    private func pump() {
        if mode == .latest {
            pumpLatest()
            return
        }
        pumpEnrichment()
        // Itens ainda em verificação contam para a meta: evita baixar páginas demais de uma vez
        while inFlight < maxConcurrent, unverifiedCount < maxEnrichmentBacklog,
              (needsMore || hasUnqueriedSearchSource), let cursor = dequeue() {
            launch(cursor)
        }
        verifyingCount = activeVerifyingCount
        if inFlight == 0 && pendingCount == 0 && unverifiedCount == 0 {
            isExhausted = true
        }
    }

    private var hasUnqueriedSearchSource: Bool {
        guard case .search = mode, queueHead < queue.count else { return false }
        return queue[queueHead].nextPage == 1
    }

    private func dequeue() -> Cursor? {
        guard queueHead < queue.count else { return nil }
        let cursor = queue[queueHead]
        queueHead += 1
        // Compacta a fila de tempos em tempos
        if queueHead > 256 {
            queue.removeFirst(queueHead)
            queueHead = 0
        }
        return cursor
    }

    /// "Recentes": primeira página de todas as fontes, depois só o que pode ser mais novo.
    private func pumpLatest() {
        while inFlight < maxConcurrentLatest, let cursor = dequeue() {
            launch(cursor)
        }
        drainLatest()
        pumpEnrichment()
        while inFlight < maxConcurrentLatest, let id = nextLatestSource(), let cursor = idleLatest.removeValue(forKey: id) {
            launch(cursor)
        }
        verifyingCount = activeVerifyingCount
        if inFlight == 0 && pendingCount == 0 && idleLatest.isEmpty && latestMerge.buffer.isEmpty && unverifiedCount == 0 {
            isExhausted = true
        }
    }

    /// Mostra os itens seguros: até a meta e, depois dela, os mais novos que algo já mostrado.
    private func drainLatest() {
        while true {
            let next: LatestMerge.Entry?
            if needsMore {
                // Publica uma primeira leva enquanto as fronteiras das fontes lentas avançam.
                let preview = visibleCount + unverifiedCount < initialRecentPreview
                next = latestMerge.popSafe() ?? (preview ? latestMerge.popProvisionalDated() : nil)
            } else if let oldestShown {
                next = latestMerge.popSafe(newerThan: oldestShown)
            } else {
                next = nil
            }
            guard let entry = next else { break }
            guard let source = sourcesById[entry.sourceId] else { continue }
            latestSortDate[entry.item.id] = entry.sortDate
            oldestShown = min(oldestShown ?? entry.sortDate, entry.sortDate)
            ingest(entry.item, source: source)
        }
    }

    /// Fonte cuja próxima página deve vir agora: a que pode ter algo mais novo do que o próximo
    /// item da fila (quando falta obra) ou do que algo já mostrado.
    private func nextLatestSource() -> String? {
        if needsMore {
            return latestMerge.sourceToFetch(among: idleLatest.keys, newerThan: latestMerge.buffer.first?.sortDate)
        }
        guard let oldestShown else { return nil }
        return latestMerge.sourceToFetch(among: idleLatest.keys, newerThan: oldestShown)
    }

    private func launch(_ cursor: Cursor) {
        inFlight += 1
        let gen = generation
        let page = cursor.nextPage
        let mode = self.mode
        let source = cursor.source
        let taskId = UUID()
        let cacheKey = pageCache == nil ? nil : CatalogPageCache.key(sourceId: source.id, mode: mode, filter: filter, page: page)
        if let cacheKey, let cached = pageCache?.page(for: cacheKey) {
            // Página pedida há pouco: entra sem ir à rede (na próxima volta, como uma resposta).
            pageTasks[taskId] = Task {
                self.pageTasks[taskId] = nil
                self.finish(cursor, page: page, result: .success(cached), generation: gen)
            }
            return
        }
        let cacheMode = self.cacheMode
        pageTasks[taskId] = Task {
            let result: Result<SourceMangaPage, Error>
            do {
                let pageResult: SourceMangaPage = try await HTTPClient.$cacheMode.withValue(cacheMode) {
                    switch mode {
                    case .popular: return try await source.fetchPopular(page: page)
                    case .latest: return try await source.fetchLatest(page: page)
                    case .search(let query): return try await source.search(query: query, page: page)
                    }
                }
                result = .success(pageResult)
                if let cacheKey, !Task.isCancelled, gen == self.generation {
                    self.pageCache?.store(pageResult, for: cacheKey)
                }
            } catch {
                result = .failure(error)
            }
            self.pageTasks[taskId] = nil
            self.finish(cursor, page: page, result: result, generation: gen)
        }
    }

    private func finish(_ cursor: Cursor, page: Int, result: Result<SourceMangaPage, Error>, generation gen: Int) {
        guard gen == generation else { return }
        inFlight -= 1
        if page == 1 { checkedSources += 1 }

        var keepGoing = false
        switch result {
        case .success(let pageResult):
            if mode == .popular {
                // Posição = (posição na fonte × nº de fontes) + ordem da fonte: alterna 1º de cada, 2º de cada…
                let stride = max(popularSourceOrder.count, 1)
                let sourceOrder = popularSourceOrder[cursor.source.id] ?? 0
                for item in pageResult.items where popularPositions[item.id] == nil {
                    let rank = popularSourceCounts[cursor.source.id, default: 0]
                    popularSourceCounts[cursor.source.id] = rank + 1
                    popularPositions[item.id] = rank * stride + sourceOrder
                }
            }
            let fresh = pageResult.items.filter { cursor.seen.insert($0.id).inserted }
            if page == 1 && !fresh.isEmpty { respondingSources += 1 }
            if !fresh.isEmpty {
                cursor.produced += fresh.count
                // Em "Recentes" os itens esperam a vez no merge por data
                if mode != .latest {
                    for item in fresh where isRelevant(item) {
                        ingest(item, source: cursor.source)
                    }
                }
            }
            // O filtro da fonte pode esvaziar uma página antes de uma página válida.
            // Uma resposta não vazia com IDs repetidos continua encerrando a fonte.
            cursor.consecutiveEmptyPages = pageResult.items.isEmpty ? cursor.consecutiveEmptyPages + 1 : 0
            keepGoing = pageResult.hasNextPage && (!fresh.isEmpty
                || (pageResult.items.isEmpty && cursor.consecutiveEmptyPages <= 3))
            cursor.nextPage = page + 1
            if mode == .latest {
                if !fresh.isEmpty { onLatestPage?(fresh) }
                latestMerge.add(fresh, from: cursor.source.id, hasMore: keepGoing, keep: isRelevant)
            }
        case .failure:
            cursor.failures += 1
            // Uma nova tentativa para falhas no meio da paginação; na primeira página desiste logo
            keepGoing = page > 1 && cursor.failures < 2
            if !keepGoing { failedSources += 1 }
        }

        if keepGoing {
            if mode == .latest {
                idleLatest[cursor.source.id] = cursor
            } else {
                queue.append(cursor)
            }
        } else {
            finishedSources += 1
            if mode == .latest { latestMerge.end(cursor.source.id) }
        }
        schedulePublish()
        pumpEnrichment()
        pump()
    }

    /// Filtro final por idioma (fontes multi-idioma podem trazer obras sem o idioma pedido).
    private func isRelevant(_ item: SourceMangaItem) -> Bool {
        guard filter != .all else { return true }
        if item.languages.isEmpty { return true }
        return item.languages.contains(where: filter.matches)
    }

    // MARK: - Verificação antes de mostrar

    private func ingest(_ item: SourceMangaItem, source: MangaSource) {
        guard !merger.contains(refId: item.id) else { return }
        // O grafo do inventário já liga o item a uma obra verificada de outra fonte: a página da
        // obra (títulos, tags) e a capa só serviriam para decidir uma fusão que já está decidida.
        // O grafo só tem obras sem conteúdo adulto, e a obra irmã já passou pela verificação.
        if merger.verifiedGraphSibling(for: item) != nil {
            graphShortcuts += 1
            merger.add(item, sourceName: source.name, coverHash: nil, adultSource: false)
            return
        }
        // Já verificada antes (cache de 14 dias)
        if let cached = MetadataCache.shared.entry(for: item.id) {
            var enriched = item
            enriched.altTitles = Self.unique(item.altTitles + cached.altTitles)
            enriched.genres = Self.unique(item.genres + cached.genres)
            // O cache só recebe resultados com metadados completos (ver finishEnrichment).
            enriched.hasFullMetadata = true
            if enriched.coverUrl == nil { enriched.coverUrl = cached.coverUrl }
            let hash = cached.coverUrl == enriched.coverUrl ? cached.hash : nil
            // Só espera quando a capa pode decidir uma fusão e falta alguma impressão digital.
            if coverJobs(for: enriched, hash: hash).isEmpty {
                merger.add(enriched, sourceName: source.name, coverHash: hash, adultSource: false)
                return
            }
            enqueue(enriched, source: source, coverHash: hash, fromCache: true)
            return
        }
        enqueue(item, source: source, coverHash: nil, fromCache: false)
    }

    private func enqueue(_ item: SourceMangaItem, source: MangaSource, coverHash: UInt64?, fromCache: Bool) {
        let key = TitleKey.normalize(item.title)
        let rank: Int
        if case .search(let query) = mode {
            rank = Self.searchRank(title: item.title, aliases: TitleKey.keys(for: item.altTitles), query: query)
        } else {
            rank = 0
        }
        let entry = Pending(item: item, source: source, key: key, searchRank: rank, coverHash: coverHash, fromCache: fromCache)
        if !key.isEmpty && verifyingKeys.contains(key) {
            waitingByKey[key, default: []].append(entry)
            waitingCount += 1
            return
        }
        if !key.isEmpty { verifyingKeys.insert(key) }
        pending.append(entry)
    }

    private func pumpEnrichment() {
        while enrichInFlight < maxEnrich, enrichmentBudget > 0 {
            let eligible = pending.indices.filter { index in
                let entry = pending[index]
                return entry.item.hasFullMetadata || enrichBySource[entry.source.id, default: 0] < maxEnrichPerSource
            }
            guard !eligible.isEmpty else { break }
            let index: Int
            if case .search = mode {
                index = eligible.min { a, b in
                    let ra = pending[a].searchRank
                    let rb = pending[b].searchRank
                    return ra == rb ? a < b : ra < rb
                }!
            } else {
                index = eligible[0]
            }
            let entry = pending[index]
            let needsMetadata = !entry.item.hasFullMetadata
            pending.remove(at: index)
            launchEnrichment(entry, needsMetadata: needsMetadata)
        }
        verifyingCount = activeVerifyingCount
    }

    private func launchEnrichment(_ entry: Pending, needsMetadata: Bool) {
        enrichInFlight += 1
        if needsMetadata { enrichBySource[entry.source.id, default: 0] += 1 }
        let gen = generation
        let timeout = metadataTimeout
        let taskId = UUID()
        enrichmentTasks[taskId] = Task {
            var result = await Self.enrich(entry.item, source: entry.source, fetchMetadata: needsMetadata, timeout: timeout)
            if result.coverHash == nil, result.item.coverUrl == entry.item.coverUrl { result.coverHash = entry.coverHash }
            // Capas só quando podem decidir a fusão. Repete porque outra obra pode ter entrado
            // enquanto baixava; a última conferência e a inserção acontecem sem pausa entre elas.
            while !Task.isCancelled, gen == self.generation {
                let jobs = self.coverJobs(for: result.item, hash: result.coverHash)
                if jobs.isEmpty { break }
                self.hashTried.formUnion(jobs.map { $0.refId ?? result.item.id })
                let hashes = await Self.hashCovers(jobs)
                guard !Task.isCancelled, gen == self.generation else { break }
                for (job, hash) in zip(jobs, hashes) {
                    guard let hash else { continue }
                    if let refId = job.refId {
                        self.merger.registerCoverHash(hash, refId: refId, sourceId: job.sourceId)
                        MetadataCache.shared.storeHash(refId: refId, coverUrl: job.url, coverHash: hash)
                    } else {
                        result.coverHash = hash
                    }
                }
            }
            self.enrichmentTasks[taskId] = nil
            guard !Task.isCancelled else { return }
            self.finishEnrichment(entry, needsMetadata: needsMetadata, result: result, generation: gen)
        }
    }

    /// Capas que faltam para o merger decidir uma fusão por imagem: a do item e uma por obra
    /// candidata que ainda não tem nenhuma. Vazio quando não há candidata (caso comum).
    private func coverJobs(for item: SourceMangaItem, hash: UInt64?) -> [CoverJob] {
        let candidates = merger.coverCandidates(for: item)
        guard !candidates.isEmpty else { return [] }
        var jobs: [CoverJob] = []
        func usable(_ url: String?) -> String? {
            guard let url, !url.isEmpty, !CoverFingerprint.looksLikePlaceholder(url) else { return nil }
            return url
        }
        if hash == nil, let url = usable(item.coverUrl), !hashTried.contains(item.id) {
            jobs.append(CoverJob(refId: nil, sourceId: item.sourceId, url: url,
                                 referer: sourcesById[item.sourceId]?.imageReferer))
        }
        for index in candidates {
            let refs = merger.works[index].refs
            guard !refs.contains(where: { merger.hasCoverHash(refId: $0.id) }) else { continue }
            guard let ref = refs.first(where: { usable($0.coverUrl) != nil && !hashTried.contains($0.id) }),
                  let url = ref.coverUrl else { continue }
            jobs.append(CoverJob(refId: ref.id, sourceId: ref.sourceId, url: url,
                                 referer: sourcesById[ref.sourceId]?.imageReferer))
        }
        return jobs
    }

    nonisolated private static func hashCovers(_ jobs: [CoverJob]) async -> [UInt64?] {
        await withTaskGroup(of: (Int, UInt64?).self) { group in
            for (index, job) in jobs.enumerated() {
                group.addTask { (index, await CoverFingerprint.hash(urlString: job.url, referer: job.referer)) }
            }
            var result = [UInt64?](repeating: nil, count: jobs.count)
            for await (index, hash) in group { result[index] = hash }
            return result
        }
    }

    private struct Enrichment {
        var item: SourceMangaItem
        var coverHash: UInt64?
        var complete: Bool
    }

    /// Busca os metadados que faltam da obra (fora da thread principal). A capa fica para
    /// `coverJobs`, que só a baixa quando há candidata a fusão.
    nonisolated private static func enrich(_ item: SourceMangaItem, source: MangaSource, fetchMetadata: Bool, timeout: Double) async -> Enrichment {
        guard !Task.isCancelled else { return Enrichment(item: item, coverHash: nil, complete: false) }
        var detail: SourceMangaDetail?
        if fetchMetadata {
            detail = await withTimeout(timeout) { try await source.fetchMetadata(remoteUrl: item.remoteUrl) }
        }
        var enriched = item
        if let detail {
            enriched.altTitles = unique(item.altTitles + detail.altTitles)
            enriched.genres = unique(item.genres + detail.genres)
            enriched.hasFullMetadata = true
        }
        if item.coverUrl == nil, let cover = detail?.coverUrl {
            enriched.coverUrl = cover
        }
        return Enrichment(item: enriched, coverHash: nil, complete: !fetchMetadata || detail != nil)
    }

    private func finishEnrichment(_ entry: Pending, needsMetadata: Bool, result: Enrichment, generation gen: Int) {
        guard gen == generation else { return }
        enrichInFlight -= 1
        if needsMetadata { enrichBySource[entry.source.id, default: 0] -= 1 }

        let item = result.item
        if entry.fromCache {
            // Títulos e tags vieram do cache: grava só a capa nova, sem renovar a validade.
            if let hash = result.coverHash, hash != entry.coverHash, let cover = item.coverUrl {
                MetadataCache.shared.storeHash(refId: item.id, coverUrl: cover, coverHash: hash)
            }
        } else if result.complete {
            MetadataCache.shared.store(
                refId: item.id,
                altTitles: item.altTitles,
                genres: item.genres,
                coverUrl: item.coverUrl,
                coverHash: result.coverHash
            )
        }
        merger.add(item, sourceName: entry.source.name, coverHash: result.coverHash, adultSource: false)

        // Libera quem esperava pelo mesmo título: agora entra direto na obra verificada
        if !entry.key.isEmpty {
            verifyingKeys.remove(entry.key)
            if let waiting = waitingByKey.removeValue(forKey: entry.key) {
                waitingCount -= waiting.count
                for other in waiting { ingest(other.item, source: other.source) }
            }
        }
        schedulePublish()
        pumpEnrichment()
        pump()
    }

    // MARK: - Publicação

    /// Agrupa atualizações próximas para a grade não redesenhar a cada obra verificada.
    private func schedulePublish() {
        guard !publishScheduled else { return }
        publishScheduled = true
        let gen = generation
        publishTask = Task {
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
            guard gen == self.generation else { return }
            self.publishTask = nil
            self.publishScheduled = false
            self.publish()
            self.pump()
        }
    }

    private func publish() {
        var list = merger.works.filter { !$0.isAdult }
        blockedCount = merger.adultCount
        verifyingCount = activeVerifyingCount
        let allVisible = list
        if !tagFilter.isEmpty {
            list = list.filter { GenreTags.matches($0.genres, all: tagFilter) }
        }
        matchingCount = list.count
        let blockedRefs = blockedCount == 0 ? [] : Set(merger.works.filter(\.isAdult).flatMap { $0.refs.map(\.id) })
        let ready = list.count >= PopularCatalogOrder.firstWorks || !isLoading
        let stableWorks = (isRefreshing || preservesPopularOrder) ? works.filter { work in
            work.refs.allSatisfy { !blockedRefs.contains($0.id) } && GenreTags.matches(work.genres, all: tagFilter)
        } : []
        switch mode {
        case .latest, .search:
            if isRefreshing && (!ready || list.isEmpty) {
                works = stableWorks
            } else if case .search(let query) = mode {
                works = Self.sortedSearchResults(list, query: query)
            } else {
                works = sortedByLatest(list)
            }
        case .popular:
            let ranked = PopularCatalogOrder.ranked(list, positions: popularPositions)
            if isRefreshing && !ready {
                works = stableWorks
            } else if preservesPopularOrder {
                works = PopularCatalogOrder.reconcile(
                    displayed: stableWorks, ranked: ranked, blockedRefs: blockedRefs,
                    replacements: isRefreshing && ready ? 2 : 0
                )
            } else {
                works = ranked
            }
        }
        if ready { isRefreshing = false }
        let freshRefs = Set(allVisible.flatMap { $0.refs.map(\.id) })
        let catalog = allVisible + stableWorks.filter { $0.refs.allSatisfy { !freshRefs.contains($0.id) } }
        loadedCount = max(allVisible.count, works.count)
        if !catalog.isEmpty || works.isEmpty {
            availableTags = GenreTags.counts(catalog.map(\.genres), includeAllGenres: true)
        }
    }

    /// Correspondências no título exibido vêm antes dos títulos alternativos;
    /// empates preservam a ordem em que as fontes retornaram os resultados.
    static func sortedSearchResults(_ list: [UnifiedWork], query: String) -> [UnifiedWork] {
        guard !TitleKey.normalize(query).isEmpty else { return list }
        let ranks = list.map { searchRank(title: $0.title, aliases: $0.titleKeys, query: query) }
        return list.indices.sorted { ranks[$0] == ranks[$1] ? $0 < $1 : ranks[$0] < ranks[$1] }.map { list[$0] }
    }

    private static func searchRank(title: String, aliases: Set<String>, query: String) -> Int {
        let normalizedQuery = TitleKey.normalize(query)
        guard !normalizedQuery.isEmpty else { return 8 }
        func quality(_ title: String) -> Int? {
            guard !title.isEmpty else { return nil }
            if title == normalizedQuery { return 0 }
            if title.hasPrefix(normalizedQuery + " ") { return 1 }
            let words = Set(title.split(separator: " "))
            let queryWords = normalizedQuery.split(separator: " ")
            if queryWords.allSatisfy({ words.contains($0) }) { return 2 }
            if title.contains(normalizedQuery) { return 3 }
            return nil
        }
        if let primary = quality(TitleKey.normalize(title)) { return primary }
        return aliases.compactMap(quality).min().map { $0 + 4 } ?? 8
    }

    /// Do capítulo mais novo para o mais antigo (empates na ordem de chegada).
    private func sortedByLatest(_ list: [UnifiedWork]) -> [UnifiedWork] {
        let keys = list.map { work in work.refs.compactMap { latestSortDate[$0.id] }.max() ?? .distantPast }
        return list.indices
            .sorted { keys[$0] != keys[$1] ? keys[$0] > keys[$1] : $0 < $1 }
            .map { list[$0] }
    }

    nonisolated private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}

/// Executa `operation`, desistindo depois de `seconds` (retorna nil em erro ou tempo esgotado).
func withTimeout<T>(_ seconds: Double, _ operation: @escaping () async throws -> T) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { try? await operation() }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}
