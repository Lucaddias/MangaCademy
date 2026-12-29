import Foundation

/// Como a atualização da biblioteca busca os capítulos de uma obra gastando o mínimo de rede.
///
/// - Consulta primeiro a fonte preferida (ou a da última leitura), depois a que o grafo do
///   inventário diz ter mais capítulos no idioma da obra, e só passa para a próxima se ela
///   falhar, estiver indisponível ou vier vazia. Capítulos novos que só saíram em outra fonte chegam
///   pelos sinais de "Recentes" e pela reconciliação periódica das fontes alternativas.
/// - Quando a fonte tem endpoint próprio, consulta a lista no idioma da obra e usa uma página
///   recente quando o histórico salvo comprova que ela tem cobertura suficiente.
/// - Uma referência vai para a rede uma vez por rodada, mesmo que apareça em duas obras.
/// - Obra ainda sem lista salva: detectar capítulo novo e preencher a lista são passos separados.
///   Se a fonte informa o total na listagem e nada saiu desde que a obra entrou na biblioteca, só o
///   total é guardado e a lista completa fica para quando for usada (`deferListSince`). Uma lista
///   parcial nunca vira a lista inicial.
enum LibraryChapterRefresh {
    /// Fontes tentadas por obra quando as anteriores falham.
    static let maxAttempts = 4
    /// Capítulos pedidos no modo "só os mais recentes".
    static let recentLimit = 100

    struct Request: Sendable {
        var work: UnifiedWork
        var preferredLanguage: String?
        /// Fonte preferida da obra ou, sem escolha, a do último capítulo lido.
        var preferredSourceId: String?
        /// Referências que "Recentes" apontou com capítulo novo: sempre consultadas.
        var signals: [String: LibraryRecentUpdates.Signal] = [:]
        /// Consulta só as referências sinalizadas (sem a busca pela fonte principal).
        var signalsOnly = false
        /// Envio mais novo salvo por referência (fonte:obra), no idioma solicitado.
        var latestKnownUploads: [String: Date] = [:]
        /// Precisa da página da obra (atualizar capa, sinopse e status).
        var needsDetail = false
        var excludedScanlators: Set<String> = []
        /// Verificação periódica ou tentativa explícita para achar lançamentos ausentes do feed.
        var reconcileAllSources = false
        /// Obra sem nenhum capítulo salvo que entrou na biblioteca nesta data: a lista completa pode
        /// esperar se nada foi lançado depois. `nil` = precisa da lista agora.
        var deferListSince: Date?
    }

    /// Resultado de uma referência, compartilhado entre as obras da mesma rodada.
    enum Outcome: Sendable {
        case details(SourceMangaDetail, [SourceChapterItem], sourceLanguage: String)
        case chapters([SourceChapterItem], sourceLanguage: String, partial: Bool)
        case failure(String, blocked: Bool)
        /// Só o total e o capítulo mais novo (lista adiada).
        case summary(SourceChapterSummary)
    }

    /// Memória de uma rodada de atualização.
    actor Round {
        private var tasks: [String: Task<Outcome?, Never>] = [:]

        func outcome(key: String, _ make: @escaping @Sendable () async -> Outcome?) async -> Outcome? {
            if let task = tasks[key] { return await task.value }
            let task = Task { await make() }
            tasks[key] = task
            return await task.value
        }
    }

    typealias SourceLookup = @Sendable (String) -> MangaSource?

    static func load(
        _ request: Request,
        filter: LanguageFilter,
        round: Round = Round(),
        sources: @escaping SourceLookup = { SourceRouter.shared.getSource(id: $0) },
        graph: WorkLoader.GraphProvider = { await WorkGraph.shared() }
    ) async -> WorkLoadState {
        var state = WorkLoadState(work: request.work)
        var required = request.work.refs.filter { request.signals[$0.id] != nil }

        func apply(_ outcome: Outcome, ref: WorkSourceRef) {
            switch outcome {
            case .details(let detail, let chapters, let language):
                state.merge(ref: ref, altTitles: detail.altTitles)
                state.add(ref: ref, sourceLanguage: language, detail: detail, chapters: chapters)
            case .chapters(let chapters, let language, let partial):
                state.addChapters(ref: ref, sourceLanguage: language, chapters: chapters, partial: partial)
            case .failure(let message, let blocked):
                if blocked { state.addBlocked(ref) }
                state.addFailure(message)
            case .summary(let summary):
                state.deferList(ref: ref, summary: summary)
            }
        }

        if !request.signalsOnly {
            let ordered = WorkLoader.refsToLoad(
                work: request.work,
                filter: filter,
                preferredLanguage: request.preferredLanguage,
                preferredSourceId: request.preferredSourceId,
                maxRefs: maxAttempts,
                graph: await graph()
            )
            if request.reconcileAllSources || request.needsDetail {
                let orderedIDs = Set(ordered.map(\.id))
                required = ordered + required.filter { !orderedIDs.contains($0.id) }
            } else {
                var consulted = Set<String>()
                for ref in ordered {
                    guard !Task.isCancelled else { break }
                    consulted.insert(ref.id)
                    // Com capítulos de outra fonte já na mão, o total não seria guardado: baixa a lista.
                    if state.chapters.isEmpty, let summary = await deferrableSummary(ref, request: request, round: round, sources: sources) {
                        state.deferList(ref: ref, summary: summary)
                        break
                    }
                    let outcome = await fetch(ref, request: request, round: round, sources: sources)
                    apply(outcome, ref: ref)
                    if state.chapters.contains(where: { chapter in
                        guard !ScanlatorFilter.isExcluded(chapter, excluded: request.excludedScanlators) else { return false }
                        guard let preferred = request.preferredLanguage, let language = chapter.language,
                              language != "all" else { return true }
                        return LanguageCode.base(language) == LanguageCode.base(preferred)
                    }) { break }
                }
                required.removeAll { consulted.contains($0.id) }
            }
        }

        // Sinais de Recentes e reconciliação completa, em paralelo e com ordem estável.
        for start in stride(from: 0, to: required.count, by: maxAttempts) {
            guard !Task.isCancelled else { break }
            let batch = Array(required.dropFirst(start).prefix(maxAttempts))
            let outcomes = await withTaskGroup(of: (Int, Outcome).self) { group in
                for (index, ref) in batch.enumerated() {
                    group.addTask { (index, await fetch(ref, request: request, round: round, sources: sources)) }
                }
                var list: [(Int, Outcome)] = []
                for await item in group { list.append(item) }
                return list.sorted { $0.0 < $1.0 }
            }
            for (index, outcome) in outcomes { apply(outcome, ref: batch[index]) }
        }
        return state
    }

    // MARK: - Lista inicial adiada

    /// Resumo da fonte quando dá para adiar a lista completa sem esconder nada: ninguém pediu a
    /// lista, o total é conhecido, vale para a obra inteira e não há lançamento depois de ela entrar
    /// na biblioteca (esse precisa aparecer em Novidades). Na dúvida, `nil`: baixa tudo.
    private static func deferrableSummary(
        _ ref: WorkSourceRef,
        request: Request,
        round: Round,
        sources: @escaping SourceLookup
    ) async -> SourceChapterSummary? {
        guard let since = request.deferListSince, request.signals.isEmpty, request.latestKnownUploads.isEmpty,
              request.excludedScanlators.isEmpty,
              let source = sources(ref.sourceId), source.supportsChapterSummary, source.language != "all" else { return nil }
        if let preferred = request.preferredLanguage,
           LanguageCode.base(preferred) != LanguageCode.base(source.language) { return nil }
        guard let outcome = await round.outcome(key: "\(ref.id)|summary", {
            (try? await source.fetchChapterSummary(remoteUrl: ref.remoteUrl)).map { .summary($0) }
        }), case .summary(let summary) = outcome, let newest = summary.newestUpload else { return nil }
        return newest <= since.addingTimeInterval(60) ? summary : nil
    }

    // MARK: - Uma referência

    private static func fetch(
        _ ref: WorkSourceRef,
        request: Request,
        round: Round,
        sources: @escaping SourceLookup
    ) async -> Outcome {
        guard let source = sources(ref.sourceId) else {
            return .failure("\(ref.sourceName): fonte indisponível", blocked: false)
        }
        let languages = request.preferredLanguage.map { [$0] } ?? []
        let scope = [ref.id, languages.joined(separator: ",")].joined(separator: "|")
        if !request.needsDetail, source.supportsRecentChapterList,
           let latestKnown = request.latestKnownUploads[ref.id],
           let recent = await round.outcome(key: "\(scope)|recent", {
               try? await fetchChapterList(source, ref: ref, languages: languages, limit: recentLimit)
           }),
           case .chapters(let list, _, _) = recent,
           !isTruncated(list, limit: recentLimit, latestKnown: latestKnown),
           request.signals[ref.id]?.matches(list) != false {
            return recent
        }

        if !request.needsDetail, source.supportsRecentChapterList,
           let list = await round.outcome(key: "\(scope)|full", {
               do {
                   return try await fetchChapterList(source, ref: ref, languages: languages, limit: nil)
               } catch {
                   return failure(error, ref: ref)
               }
           }) {
            return list
        }
        // A página da obra não depende do idioma pedido: uma ida à rede por referência na rodada.
        let details = await round.outcome(key: "\(ref.id)|detail") {
            do {
                let (detail, chapters) = try await source.fetchDetails(remoteUrl: ref.remoteUrl)
                return .details(detail, chapters, sourceLanguage: source.language)
            } catch {
                return failure(error, ref: ref)
            }
        }
        return details ?? .failure("\(ref.sourceName): nenhum capítulo encontrado", blocked: false)
    }

    private static func failure(_ error: Error, ref: WorkSourceRef) -> Outcome {
        let blocked: Bool
        if case HTTPError.blocked = error { blocked = true } else { blocked = false }
        return .failure("\(ref.sourceName): \(error.localizedDescription)", blocked: blocked)
    }

    private static func fetchChapterList(
        _ source: MangaSource,
        ref: WorkSourceRef,
        languages: [String],
        limit: Int?
    ) async throws -> Outcome? {
        guard let list = try await source.fetchChapterList(remoteUrl: ref.remoteUrl, languages: languages, limit: limit),
              !list.isEmpty else { return nil }
        return .chapters(list, sourceLanguage: source.language, partial: limit != nil)
    }

    /// Lista "só os mais recentes" que pode ter deixado capítulo novo de fora: o mais antigo dela é
    /// mais novo que o último salvo (algumas fontes devolvem só os 3 últimos, então não basta contar).
    /// Sem datas, só desconfia quando veio cheia.
    static func isTruncated(_ list: [SourceChapterItem], limit: Int, latestKnown: Date?) -> Bool {
        guard let latestKnown else { return list.count >= limit }
        guard let oldest = list.compactMap(\.uploadDate).min() else { return true }
        return oldest > latestKnown
    }
}
