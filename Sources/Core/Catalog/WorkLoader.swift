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
    private var details: [(language: String, detail: SourceMangaDetail)] = []

    public init(work: UnifiedWork) {
        self.work = work
    }

    /// Fontes que já responderam.
    public var loadedSourceCount: Int { details.count }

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

/// Carrega uma obra unificada em todas as fontes onde ela existe (sem UI).
///
/// Não é preso à MainActor: a rede e o parsing rodam fora da thread principal, e o estado só é
/// mesclado pela própria tarefa que chamou `load()`. A interface recebe um instantâneo imutável
/// pelo `onUpdate`, já na MainActor.
public final class WorkLoader {
    public private(set) var state: WorkLoadState
    /// Fontes sendo consultadas agora.
    public private(set) var pendingSources = 0
    /// Chamado após cada fonte responder ou falhar, na MainActor.
    public var onUpdate: (@MainActor (WorkLoadState, Int) -> Void)?

    private let filter: LanguageFilter
    /// Procura a obra também no MangaDex (desligado na atualização da biblioteca).
    private let lookupOtherLanguages: Bool
    /// Limita a consulta às fontes deste idioma (nil = todas).
    private let preferredLanguage: String?
    /// Fonte preferida pelo usuário para priorizar quando há múltiplas referências.
    private let preferredSourceId: String?
    /// Teto de fontes consultadas por obra (nil = todas).
    private let maxRefs: Int?
    private var loadedRefIds = Set<String>()
    private static let maxConcurrentSources = 6

    public init(
        work: UnifiedWork,
        filter: LanguageFilter,
        lookupOtherLanguages: Bool = true,
        preferredLanguage: String? = nil,
        preferredSourceId: String? = nil,
        maxRefs: Int? = nil
    ) {
        self.state = WorkLoadState(work: work)
        self.filter = filter
        self.lookupOtherLanguages = lookupOtherLanguages
        self.preferredLanguage = preferredLanguage
        self.preferredSourceId = preferredSourceId
        self.maxRefs = maxRefs
    }

    /// Fontes que esta carga vai consultar, na ordem de prioridade.
    ///
    /// Na atualização da biblioteca passamos o idioma preferido da obra e um teto de fontes:
    /// consultar todas as fontes/idiomas de cada obra é o que deixava a atualização lenta.
    static func refsToLoad(
        work: UnifiedWork,
        filter: LanguageFilter,
        preferredLanguage: String?,
        preferredSourceId: String? = nil,
        maxRefs: Int?
    ) -> [WorkSourceRef] {
        func effectiveLanguages(_ ref: WorkSourceRef) -> [String] {
            if !ref.languages.isEmpty { return ref.languages }
            if let sourceLang = SourceRouter.shared.getSource(id: ref.sourceId)?.language {
                return [sourceLang]
            }
            return ["all"]
        }
        func matchesPreferred(_ ref: WorkSourceRef) -> Bool {
            guard let preferredLanguage else { return false }
            return effectiveLanguages(ref).contains { language in
                language == "all" || LanguageCode.base(language) == LanguageCode.base(preferredLanguage)
            }
        }
        func rank(_ ref: WorkSourceRef) -> Int {
            if matchesPreferred(ref) { return 0 }
            let matchesFilter = effectiveLanguages(ref).contains { language in
                language == "all" || filter.matches(language)
            }
            return matchesFilter ? 1 : 2
        }
        let sorted = work.refs.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            let aPreferredSource = preferredSourceId != nil && a.sourceId == preferredSourceId
            let bPreferredSource = preferredSourceId != nil && b.sourceId == preferredSourceId
            if aPreferredSource != bPreferredSource { return aPreferredSource }
            let aPrimary = a.id == work.id
            let bPrimary = b.id == work.id
            if aPrimary != bPrimary { return aPrimary }
            return a.sourceName < b.sourceName
        }
        var refs = sorted
        if preferredLanguage != nil {
            let matching = sorted.filter { matchesPreferred($0) }
            if !matching.isEmpty { refs = matching }
        }
        if let maxRefs { refs = Array(refs.prefix(maxRefs)) }
        return refs
    }

    /// Consulta as fontes da obra (as do idioma preferido primeiro, no máximo 6 ao mesmo tempo)
    /// e procura a mesma obra no MangaDex para listar mais idiomas.
    public func load() async {
        let existingRefs = state.work.refs
        let titleKeys = state.work.titleKeys
        let titles = [state.work.title] + existingRefs.map(\.title)
        let refs = Self.refsToLoad(
            work: state.work,
            filter: filter,
            preferredLanguage: preferredLanguage,
            preferredSourceId: preferredSourceId,
            maxRefs: maxRefs
        )
        var pending = refs.makeIterator()

        await withTaskGroup(of: SourceOutcome.self) { group in
            if lookupOtherLanguages, !existingRefs.contains(where: { $0.sourceId == "mangadex" }) {
                pendingSources += 1
                group.addTask {
                    await Self.lookupMultiLanguage(sourceId: "mangadex", titles: titles, titleKeys: titleKeys)
                }
            }
            for _ in 0..<Self.maxConcurrentSources {
                guard let ref = pending.next(), loadedRefIds.insert(ref.id).inserted else { break }
                pendingSources += 1
                group.addTask { await Self.fetch(ref) }
            }
            await publish()

            while let outcome = await group.next() {
                pendingSources = max(0, pendingSources - 1)
                apply(outcome)
                await publish()
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let ref = pending.next(), loadedRefIds.insert(ref.id).inserted {
                    pendingSources += 1
                    group.addTask { await Self.fetch(ref) }
                }
            }
        }
        await publish()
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
    }

    private static func fetch(_ ref: WorkSourceRef) async -> SourceOutcome {
        guard let source = SourceRouter.shared.getSource(id: ref.sourceId) else {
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
        titleKeys: Set<String>
    ) async -> SourceOutcome {
        guard let source = SourceRouter.shared.getSource(id: sourceId) else {
            return SourceOutcome(
                ref: nil, sourceLanguage: "all", detail: nil, chapters: [],
                altTitles: [], failure: nil, blocked: false
            )
        }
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
                        blocked: false
                    )
                } catch {
                    return SourceOutcome(
                        ref: ref,
                        sourceLanguage: source.language,
                        detail: nil,
                        chapters: [],
                        altTitles: [],
                        failure: "\(source.name): \(error.localizedDescription)",
                        blocked: isBlocked(error)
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
                blocked: false
            )
        }
        return SourceOutcome(
            ref: nil, sourceLanguage: "all", detail: nil, chapters: [],
            altTitles: [], failure: nil, blocked: false
        )
    }

    private static func isBlocked(_ error: Error) -> Bool {
        if case HTTPError.blocked = error { return true }
        return false
    }
}
