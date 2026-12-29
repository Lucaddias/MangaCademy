import Foundation
import SwiftData

/// Estado salvo dos capítulos (`Chapter` do SwiftData): lido, marcador, página, lista das obras
/// da biblioteca e contador de não lidos.
@MainActor
enum ChapterStore {
    // MARK: - Registro de um capítulo

    /// Registro salvo do capítulo, ou nil se ele nunca foi lido/marcado/sincronizado.
    static func record(for chapter: SourceChapterItem, mangaId: String, context: ModelContext) -> Chapter? {
        let id = Chapter.storageId(mangaId: mangaId, sourceId: chapter.sourceId, remoteUrl: chapter.remoteUrl)
        var descriptor = FetchDescriptor<Chapter>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Registro do capítulo, criado se ainda não existir.
    static func ensureRecord(for chapter: SourceChapterItem, mangaId: String, context: ModelContext) -> Chapter {
        if let existing = record(for: chapter, mangaId: mangaId, context: context) {
            return existing
        }
        return insertRecord(for: chapter, mangaId: mangaId, context: context)
    }

    private static func insertRecord(for chapter: SourceChapterItem, mangaId: String, context: ModelContext) -> Chapter {
        let record = Chapter(
            mangaId: mangaId,
            remoteUrl: chapter.remoteUrl,
            name: chapter.name,
            chapterNumber: chapter.chapterNumber,
            orderIndex: chapter.orderIndex,
            scanlator: chapter.scanlator,
            uploadDate: chapter.uploadDate,
            sourceId: chapter.sourceId,
            language: chapter.language,
            mangaRemoteUrl: chapter.mangaRemoteUrl
        )
        context.insert(record)
        return record
    }

    // MARK: - Ações

    /// Marca como lido/não lido. Ao desmarcar, desmarca também o mesmo capítulo vindo de outras
    /// fontes (mesmo idioma e número), senão ele continuaria aparecendo como lido.
    static func setRead(_ read: Bool, chapter: SourceChapterItem, mangaId: String, mangaTitle: String? = nil, context: ModelContext) {
        let record = ensureRecord(for: chapter, mangaId: mangaId, context: context)
        let newlyRead = read && !record.isRead
        record.isRead = read
        if read {
            record.lastReadDate = Date()
        } else {
            let key = progressKey(language: chapter.language, chapterNumber: chapter.chapterNumber, name: chapter.name)
            for other in records(mangaId: mangaId, context: context) where other.isRead && progressKey(other) == key {
                other.isRead = false
            }
        }
        refreshUnreadCount(mangaId: mangaId, context: context)
        if (try? context.save()) != nil, newlyRead {
            syncRead([chapter.chapterNumber], mangaId: mangaId, mangaTitle: mangaTitle, context: context)
        }
    }

    /// Marca vários capítulos de uma vez ("Marcar todos como lidos", seleção), salvando uma vez só.
    /// Ao desmarcar, desmarca também os mesmos capítulos vindos de outras fontes.
    static func setRead(_ read: Bool, chapters: [SourceChapterItem], mangaId: String, mangaTitle: String? = nil, context: ModelContext) {
        guard !chapters.isEmpty else { return }
        let existing = records(mangaId: mangaId, context: context)
        let byId = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Date()
        var newlyRead: [Double] = []
        for chapter in chapters {
            let id = Chapter.storageId(mangaId: mangaId, sourceId: chapter.sourceId, remoteUrl: chapter.remoteUrl)
            // Sem registro = nunca foi lido: não precisa criar um só para desmarcar
            guard read || byId[id] != nil else { continue }
            let record = byId[id] ?? insertRecord(for: chapter, mangaId: mangaId, context: context)
            if record.isRead != read {
                record.isRead = read
                if read {
                    record.lastReadDate = now
                    newlyRead.append(chapter.chapterNumber)
                }
            }
        }
        if !read {
            let keys = Set(chapters.map { progressKey($0) })
            for other in existing where other.isRead && keys.contains(progressKey(other)) {
                other.isRead = false
            }
        }
        refreshUnreadCount(mangaId: mangaId, context: context)
        if (try? context.save()) != nil {
            syncRead(newlyRead, mangaId: mangaId, mangaTitle: mangaTitle, context: context)
        }
    }

    static func setBookmarked(_ bookmarked: Bool, chapter: SourceChapterItem, mangaId: String, context: ModelContext) {
        ensureRecord(for: chapter, mangaId: mangaId, context: context).isBookmarked = bookmarked
        try? context.save()
    }

    /// Guarda a página onde a leitura está (contando de 1).
    static func saveProgress(page: Int, totalPages: Int, chapter: SourceChapterItem, mangaId: String, context: ModelContext) {
        let record = ensureRecord(for: chapter, mangaId: mangaId, context: context)
        record.lastPageRead = page
        record.totalPages = totalPages
        record.lastReadDate = Date()
        try? context.save()
    }

    // MARK: - Lista das obras da biblioteca

    /// Salva a lista atual de capítulos (já agrupada e sem repetição) de uma obra da biblioteca.
    ///
    /// Capítulos que entram pela primeira vez ganham `dateFetch = now`, o que os torna novidades
    /// (`dateFetch > favoriteAt`). Não são novidade: a primeira lista salva da obra e um capítulo
    /// cujo número já existia no mesmo idioma vindo de outra fonte.
    /// - Returns: os IDs dos registros que entraram agora como novidade. O chamador usa isso para
    ///   avisar sem precisar reler o banco.
    /// - Parameter save: quando `false`, a atualização em lote salva o contexto de tempos em
    ///   tempos, em vez de gravar (e acordar as `@Query`) uma vez por obra.
    @discardableResult
    static func sync(
        _ chaptersByLanguage: [String: [SourceChapterItem]],
        manga: Manga,
        context: ModelContext,
        now: Date = Date(),
        save: Bool = true,
        baselineOnly: Bool = false
    ) -> Set<String> {
        guard let newIds = try? mergeChapters(chaptersByLanguage, manga: manga, context: context, now: now, baselineOnly: baselineOnly) else { return [] }
        if save, context.hasChanges { try? context.save() }
        return newIds
    }

    /// Lê e altera os modelos apenas no executor do contexto recebido.
    nonisolated static func mergeChapters(
        _ chaptersByLanguage: [String: [SourceChapterItem]],
        manga: Manga,
        context: ModelContext,
        now: Date,
        baselineOnly: Bool = false
    ) throws -> Set<String> {
        let mangaId = manga.id
        let existing = try context.fetch(FetchDescriptor<Chapter>(predicate: #Predicate { $0.mangaId == mangaId }))
        var byId = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var knownKeys = Set(existing.map(progressKey))
        var newIds = Set<String>()
        let isFirstSync = baselineOnly || !existing.contains { $0.dateFetch != nil }
        let baseline = min(manga.favoriteAt ?? now, now)

        func isPublishedAfterFavorite(_ uploadDate: Date?) -> Bool {
            guard !baselineOnly,
                  let favoriteAt = manga.favoriteAt,
                  now.timeIntervalSince(favoriteAt) > 300,
                  let uploadDate else { return false }
            return uploadDate > favoriteAt.addingTimeInterval(60) && uploadDate <= now.addingTimeInterval(3_600)
        }

        for list in chaptersByLanguage.values {
            for item in list {
                let id = Chapter.storageId(mangaId: manga.id, sourceId: item.sourceId, remoteUrl: item.remoteUrl)
                let key = progressKey(item)
                let record: Chapter
                if let found = byId[id] {
                    record = found
                    if record.name != item.name { record.name = item.name }
                    if record.scanlator != item.scanlator { record.scanlator = item.scanlator }
                    if record.chapterNumber != item.chapterNumber { record.chapterNumber = item.chapterNumber }
                    if record.uploadDate != item.uploadDate { record.uploadDate = item.uploadDate }
                    if record.orderIndex != item.orderIndex { record.orderIndex = item.orderIndex }
                    if record.language != item.language { record.language = item.language }
                    if record.mangaRemoteUrl != item.mangaRemoteUrl { record.mangaRemoteUrl = item.mangaRemoteUrl }
                    if record.dateFetch == nil {
                        record.dateFetch = isPublishedAfterFavorite(item.uploadDate) ? now : baseline
                    } else if !baselineOnly,
                              let favoriteAt = manga.favoriteAt,
                              let fetched = record.dateFetch,
                              fetched <= favoriteAt.addingTimeInterval(1),
                              isPublishedAfterFavorite(item.uploadDate),
                              let upload = item.uploadDate {
                        record.dateFetch = upload
                    }
                } else {
                    record = Chapter(
                        mangaId: manga.id,
                        remoteUrl: item.remoteUrl,
                        name: item.name,
                        chapterNumber: item.chapterNumber,
                        orderIndex: item.orderIndex,
                        scanlator: item.scanlator,
                        uploadDate: item.uploadDate,
                        sourceId: item.sourceId,
                        language: item.language,
                        mangaRemoteUrl: item.mangaRemoteUrl
                    )
                    let isNew = !knownKeys.contains(key) && (!isFirstSync || isPublishedAfterFavorite(item.uploadDate))
                    record.dateFetch = isNew ? now : baseline
                    context.insert(record)
                    record.manga = manga
                    byId[id] = record
                    if isNew { newIds.insert(id) }
                }
                if record.manga == nil { record.manga = manga }
                knownKeys.insert(key)
            }
        }
        let allRecords = Array(byId.values)
        refreshUnreadCount(manga: manga, records: allRecords)
        refreshStats(manga: manga, records: allRecords, now: now)
        return newIds
    }

    // MARK: - Lista completa adiada

    /// A lista completa ainda não foi baixada: `chapterCount` é o total declarado pela fonte e
    /// nenhum registro veio de uma sincronização (pode haver progresso de leitura avulso).
    nonisolated static func isListPending(_ manga: Manga, records: [Chapter]) -> Bool {
        manga.chapterCount > records.count && !records.contains { $0.dateFetch != nil }
    }

    /// Guarda o total de uma obra sem lista salva. Não cria capítulos: uma lista incompleta no banco
    /// esconderia os que faltam. Não mexe em obra que já tem algum registro.
    nonisolated static func markListPending(_ summary: SourceChapterSummary, manga: Manga, context: ModelContext) throws {
        let mangaId = manga.id
        guard try context.fetchCount(FetchDescriptor<Chapter>(predicate: #Predicate { $0.mangaId == mangaId })) == 0 else { return }
        if manga.chapterCount != summary.chapterCount { manga.chapterCount = summary.chapterCount }
        if manga.unreadCount != summary.chapterCount { manga.unreadCount = summary.chapterCount }
        if manga.latestUploadAt != summary.newestUpload { manga.latestUploadAt = summary.newestUpload }
    }

    /// Insere capítulos de uma lista recente ao redor dos capítulos já salvos.
    /// Mantém a ordem relativa das entradas antigas, inclusive as que não vieram na lista.
    nonisolated static func alignPartialOrder(_ items: [SourceChapterItem], existing: [Chapter]) -> [SourceChapterItem] {
        func key(_ sourceId: String?, _ remoteUrl: String) -> String {
            Chapter.storageId(mangaId: "", sourceId: sourceId, remoteUrl: remoteUrl)
        }
        let saved = existing.sorted { ($0.orderIndex, $0.id) < ($1.orderIndex, $1.id) }
        let offsets = Dictionary(saved.enumerated().map { (key($1.sourceId, $1.remoteUrl), $0) }, uniquingKeysWith: { first, _ in first })
        var insertions: [Int: [SourceChapterItem]] = [:]
        var pending: [SourceChapterItem] = []
        var previous: Int?
        for item in items {
            if let offset = offsets[key(item.sourceId, item.remoteUrl)] {
                insertions[offset, default: []].append(contentsOf: pending)
                pending.removeAll(keepingCapacity: true)
                previous = offset
            } else {
                pending.append(item)
            }
        }
        let tail = previous.map { $0 + 1 } ?? 0
        insertions[tail, default: []].append(contentsOf: pending)

        var resolved: [String: Int] = [:]
        var cursor = (saved.first?.orderIndex ?? 0) - (insertions[0]?.count ?? 0)
        for (offset, record) in saved.enumerated() {
            let new = insertions[offset] ?? []
            cursor = max(cursor, record.orderIndex - new.count)
            for item in new {
                resolved[key(item.sourceId, item.remoteUrl)] = cursor
                cursor += 1
            }
            record.orderIndex = max(cursor, record.orderIndex)
            resolved[key(record.sourceId, record.remoteUrl)] = record.orderIndex
            cursor = record.orderIndex + 1
        }
        for item in insertions[saved.count] ?? [] {
            resolved[key(item.sourceId, item.remoteUrl)] = cursor
            cursor += 1
        }
        return items.map { reordered($0, resolved[key($0.sourceId, $0.remoteUrl)] ?? $0.orderIndex) }
    }

    private nonisolated static func reordered(_ item: SourceChapterItem, _ orderIndex: Int) -> SourceChapterItem {
        SourceChapterItem(
            remoteUrl: item.remoteUrl, name: item.name, chapterNumber: item.chapterNumber, orderIndex: orderIndex,
            scanlator: item.scanlator, uploadDate: item.uploadDate, language: item.language,
            sourceId: item.sourceId, mangaRemoteUrl: item.mangaRemoteUrl
        )
    }

    /// Números usados para ordenar a biblioteca e prever o próximo capítulo.
    nonisolated static func refreshStats(manga: Manga, records: [Chapter], now: Date = Date()) {
        guard !isListPending(manga, records: records) else { return }
        let language = manga.preferredLanguage ?? mostCommonLanguage(records)
        let inLanguage = records.filter { ($0.language ?? "all") == (language ?? "all") }
        let count = Set(inLanguage.map(progressKey)).count
        if manga.chapterCount != count { manga.chapterCount = count }
        let latest = records.compactMap(\.uploadDate).max()
        if manga.latestUploadAt != latest { manga.latestUploadAt = latest }
        // "Última atualização" = quando entrou capítulo novo.
        if let newest = records.compactMap(\.dateFetch).max(), newest > (manga.favoriteAt ?? .distantPast) {
            manga.lastUpdated = newest
        }
        let next = UpdateSchedule.nextUpdate(uploadDates: inLanguage.compactMap(\.uploadDate), now: now)
        if manga.nextUpdateAt != next { manga.nextUpdateAt = next }
    }

    /// Marca todos os capítulos salvos da obra como lidos ou não lidos.
    static func setAllRead(_ read: Bool, mangaId: String, context: ModelContext) {
        var newlyRead: [Double] = []
        for record in records(mangaId: mangaId, context: context) where record.isRead != read {
            record.isRead = read
            if read {
                record.lastReadDate = Date()
                newlyRead.append(record.chapterNumber)
            }
        }
        refreshUnreadCount(mangaId: mangaId, context: context)
        if (try? context.save()) != nil {
            syncRead(newlyRead, mangaId: mangaId, context: context)
        }
    }

    /// Marca como lidos todos os capítulos antes deste na ordem de leitura (números menores).
    static func markPreviousRead(before chapter: SourceChapterItem, in list: [SourceChapterItem], mangaId: String, mangaTitle: String? = nil, context: ModelContext) {
        guard let index = list.firstIndex(where: { $0.id == chapter.id }) else { return }
        var newlyRead: [Double] = []
        // A lista está do mais novo para o mais antigo: os anteriores vêm depois.
        for item in list[(index + 1)...] {
            let record = ensureRecord(for: item, mangaId: mangaId, context: context)
            if !record.isRead {
                record.isRead = true
                record.lastReadDate = Date()
                newlyRead.append(item.chapterNumber)
            }
        }
        refreshUnreadCount(mangaId: mangaId, context: context)
        if (try? context.save()) != nil {
            syncRead(newlyRead, mangaId: mangaId, mangaTitle: mangaTitle, context: context)
        }
    }

    private static func syncRead(_ numbers: [Double], mangaId: String, mangaTitle: String? = nil, context: ModelContext) {
        #if NEXUS_INTEGRATION
        let nexus = NexusConnection.shared
        guard !numbers.isEmpty, nexus.profile != nil else { return }
        let descriptor = FetchDescriptor<Manga>(predicate: #Predicate { $0.id == mangaId })
        if let manga = try? context.fetch(descriptor).first {
            nexus.chaptersRead(numbers, work: .init(manga))
        } else if let mangaTitle {
            nexus.chaptersRead(numbers, work: .init(title: mangaTitle))
        }
        #endif
    }

    /// Lista salva de uma obra da biblioteca no idioma dela, sem repetição, do mais novo para o
    /// mais antigo (para abrir o leitor sem rede).
    static func savedChapterList(for manga: Manga, context: ModelContext) -> [SourceChapterItem] {
        let saved = records(mangaId: manga.id, context: context).filter { $0.dateFetch != nil }
        let byLanguage = SourceAggregator.shared.chaptersByLanguage(saved.map(item(from:)), preferredSourceId: manga.preferredSourceId)
        let language = manga.preferredLanguage ?? mostCommonLanguage(saved) ?? "all"
        let excluded = Set(manga.excludedScanlators)
        return (byLanguage[language] ?? byLanguage.values.first ?? []).filter { !ScanlatorFilter.isExcluded($0, excluded: excluded) }
    }

    nonisolated static func item(from record: Chapter) -> SourceChapterItem {
        SourceChapterItem(
            remoteUrl: record.remoteUrl,
            name: record.name,
            chapterNumber: record.chapterNumber,
            orderIndex: record.orderIndex,
            scanlator: record.scanlator,
            uploadDate: record.uploadDate,
            language: record.language,
            sourceId: record.sourceId ?? "",
            mangaRemoteUrl: record.mangaRemoteUrl ?? ""
        )
    }

    // MARK: - Não lidos

    /// Recalcula `Manga.unreadCount`, se a obra estiver salva.
    static func refreshUnreadCount(mangaId: String, context: ModelContext) {
        var descriptor = FetchDescriptor<Manga>(predicate: #Predicate { $0.id == mangaId })
        descriptor.fetchLimit = 1
        guard let manga = try? context.fetch(descriptor).first else { return }
        refreshUnreadCount(manga: manga, context: context)
    }

    static func refreshUnreadCount(manga: Manga, context: ModelContext) {
        refreshUnreadCount(manga: manga, records: records(mangaId: manga.id, context: context))
    }

    nonisolated static func refreshUnreadCount(manga: Manga, records: [Chapter]) {
        let count = isListPending(manga, records: records)
            ? max(0, manga.chapterCount - Set(records.filter(\.isRead).map(progressKey)).count)
            : unreadCount(records, language: manga.preferredLanguage)
        if manga.unreadCount != count { manga.unreadCount = count }
    }

    /// Capítulos não lidos no idioma escolhido para a obra (sem a escolha, no idioma com mais
    /// capítulos). O mesmo número vindo de várias fontes conta uma vez, e conta como lido se
    /// qualquer uma delas foi lida.
    nonisolated static func unreadCount(_ records: [Chapter], language: String?) -> Int {
        let language = language ?? mostCommonLanguage(records)
        var readByKey: [String: Bool] = [:]
        for record in records where (record.language ?? "all") == (language ?? "all") {
            let key = progressKey(record)
            readByKey[key] = (readByKey[key] ?? false) || record.isRead
        }
        return readByKey.values.filter { !$0 }.count
    }

    nonisolated private static func mostCommonLanguage(_ records: [Chapter]) -> String? {
        var counts: [String: Int] = [:]
        for record in records { counts[record.language ?? "all", default: 0] += 1 }
        let best = counts.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key
        return best == "all" ? nil : best
    }

    // MARK: - Chaves

    /// "Mesmo capítulo" para progresso: idioma + número (ou nome, sem número).
    nonisolated static func progressKey(language: String?, chapterNumber: Double, name: String) -> String {
        "\(language ?? "all")|\(SourceAggregator.dedupeKey(chapterNumber: chapterNumber, name: name))"
    }

    nonisolated static func progressKey(_ record: Chapter) -> String {
        progressKey(language: record.language, chapterNumber: record.chapterNumber, name: record.name)
    }

    nonisolated static func progressKey(_ item: SourceChapterItem) -> String {
        progressKey(language: item.language, chapterNumber: item.chapterNumber, name: item.name)
    }

    static func records(mangaId: String, context: ModelContext) -> [Chapter] {
        (try? context.fetch(FetchDescriptor<Chapter>(predicate: #Predicate { $0.mangaId == mangaId }))) ?? []
    }
}

/// Leitura rápida do estado salvo dos capítulos de uma obra, para a lista do detalhe.
struct ChapterProgress {
    private var byId: [String: Chapter] = [:]
    private var readKeys = Set<String>()
    let mangaId: String

    init(records: [Chapter], mangaId: String) {
        self.mangaId = mangaId
        for record in records {
            byId[record.id] = record
            if record.isRead { readKeys.insert(ChapterStore.progressKey(record)) }
        }
    }

    func record(_ chapter: SourceChapterItem) -> Chapter? {
        byId[Chapter.storageId(mangaId: mangaId, sourceId: chapter.sourceId, remoteUrl: chapter.remoteUrl)]
    }

    /// Lido nesta fonte ou o mesmo capítulo lido em outra fonte.
    func isRead(_ chapter: SourceChapterItem) -> Bool {
        record(chapter)?.isRead == true || readKeys.contains(ChapterStore.progressKey(chapter))
    }

    func isBookmarked(_ chapter: SourceChapterItem) -> Bool {
        record(chapter)?.isBookmarked == true
    }

    /// Página onde parou (contando de 1), se o capítulo foi aberto e não terminado.
    func pageInProgress(_ chapter: SourceChapterItem) -> Int? {
        guard let record = record(chapter), !isRead(chapter), record.lastPageRead > 0 else { return nil }
        return record.lastPageRead
    }

    var hasAnyRead: Bool { !readKeys.isEmpty }
}
