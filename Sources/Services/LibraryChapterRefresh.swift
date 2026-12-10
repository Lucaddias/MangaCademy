import Foundation

/// Como a atualização da biblioteca busca os capítulos de uma obra gastando o mínimo de rede.
///
/// - Consulta primeiro a fonte preferida (ou a da última leitura) e só passa para a próxima se ela
///   falhar, estiver indisponível ou vier vazia. Capítulos novos que só saíram em outra fonte chegam
///   pelos sinais de "Recentes" e pela reconciliação periódica das fontes alternativas.
/// - Quando a fonte tem endpoint próprio, consulta a lista no idioma da obra e usa uma página
///   recente quando o histórico salvo comprova que ela tem cobertura suficiente.
/// - Uma referência vai para a rede uma vez por rodada, mesmo que apareça em duas obras.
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
    }

    /// Resultado de uma referência, compartilhado entre as obras da mesma rodada.
    enum Outcome: Sendable {
        case details(SourceMangaDetail, [SourceChapterItem], sourceLanguage: String)
        case chapters([SourceChapterItem], sourceLanguage: String, partial: Bool)
        case failure(String, blocked: Bool)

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
        sources: @escaping SourceLookup = { SourceRouter.shared.getSource(id: $0) }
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
            }
        }

        if !request.signalsOnly {
            let ordered = WorkLoader.refsToLoad(
                work: request.work,
                filter: filter,
                preferredLanguage: request.preferredLanguage,
                preferredSourceId: request.preferredSourceId,
                maxRefs: maxAttempts
            )
            if request.reconcileAllSources || request.needsDetail {
                let orderedIDs = Set(ordered.map(\.id))
                required = ordered + required.filter { !orderedIDs.contains($0.id) }
            } else {
                var consulted = Set<String>()
                for ref in ordered {
                    guard !Task.isCancelled else { break }
                    consulted.insert(ref.id)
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

        let needsDetail = request.needsDetail
        let mode = needsDetail ? "detail" : "full"
        let outcome = await round.outcome(key: "\(scope)|\(mode)") {
            do {
                if !needsDetail, source.supportsRecentChapterList,
                   let chapters = try await fetchChapterList(source, ref: ref, languages: languages, limit: nil) {
                    return chapters
                }
                let (detail, chapters) = try await source.fetchDetails(remoteUrl: ref.remoteUrl)
                return .details(detail, chapters, sourceLanguage: source.language)
            } catch {
                let blocked: Bool
                if case HTTPError.blocked = error { blocked = true } else { blocked = false }
                return .failure("\(ref.sourceName): \(error.localizedDescription)", blocked: blocked)
            }
        }
        return outcome ?? .failure("\(ref.sourceName): nenhum capítulo encontrado", blocked: false)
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
