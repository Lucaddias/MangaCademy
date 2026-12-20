import Foundation

/// MangaDex via API oficial — fonte nativa multi-idioma.
/// Uma única fonte cobre os 60+ idiomas: cada obra informa em quais idiomas tem capítulos.
public final class MangaDexSource: LanguageScopedSource {
    public let id = "mangadex"
    public let name = "MangaDex"
    public let language = "all"
    public let baseUrl = "https://mangadex.org"
    public var imageReferer: String? { nil }

    private let api: String
    private let userAgent = "MangaCademy-iOS/1.0"
    private let pageSize = 24
    private let languageFilter: LanguageFilter
    private let http: HTTPClient

    public init(languageFilter: LanguageFilter = .all, http: HTTPClient = .shared, api: String = "https://api.mangadex.org") {
        self.languageFilter = languageFilter
        self.http = http
        self.api = api
    }

    public func scoped(to filter: LanguageFilter) -> MangaSource? {
        MangaDexSource(languageFilter: filter, http: http, api: api)
    }

    private let contentRatings = ["safe", "suggestive"]

    // MARK: - Catálogo

    public func fetchPopular(page: Int) async throws -> SourceMangaPage {
        try await list(page: page, extra: [("order[followedCount]", "desc")])
    }

    /// Como no Mihon: os capítulos mais novos no idioma do filtro (e não o último capítulo em
    /// qualquer idioma), uma obra por vez, na ordem em que saíram.
    public func fetchLatest(page: Int) async throws -> SourceMangaPage {
        let limit = 100
        let offset = (page - 1) * limit
        guard offset + limit <= 10_000 else { return .empty }
        var params: [(String, String)] = [
            ("limit", "\(limit)"),
            ("offset", "\(offset)"),
            ("order[readableAt]", "desc"),
            ("includeFutureUpdates", "0"),
            ("includeExternalUrl", "0"),
            ("includeEmptyPages", "0"),
        ]
        params += contentRatings.map { ("contentRating[]", $0) }
        params += languageFilter.mangaDexLanguages.map { ("translatedLanguage[]", $0) }
        guard let root = try await http.json(url("/chapter", params), userAgent: userAgent) as? [String: Any] else { return .empty }

        var order: [String] = []
        var newest: [String: (name: String, date: Date?)] = [:]
        for chapter in root.array("data") {
            guard let mangaId = chapter.array("relationships").first(where: { $0.string("type") == "manga" })?.string("id"),
                  newest[mangaId] == nil else { continue }
            let attrs = chapter.dict("attributes") ?? [:]
            order.append(mangaId)
            newest[mangaId] = (
                attrs.string("chapter").map { "Cap. \($0)" } ?? attrs.string("title")?.nilIfEmpty ?? "Oneshot",
                attrs.string("readableAt").flatMap(DateParsing.iso)
            )
        }
        let total = root.int("total") ?? 0
        let hasNext = offset + limit < min(total, 10_000)
        guard !order.isEmpty else { return SourceMangaPage(items: [], hasNextPage: hasNext) }

        var mangaParams: [(String, String)] = [("limit", "\(order.count)"), ("includes[]", "cover_art")]
        mangaParams += order.map { ("ids[]", $0) }
        mangaParams += contentRatings.map { ("contentRating[]", $0) }
        guard let mangaRoot = try await http.json(url("/manga", mangaParams), userAgent: userAgent) as? [String: Any] else { return .empty }
        let byId = Dictionary(
            mangaRoot.array("data").compactMap { manga in manga.string("id").map { ($0, manga) } },
            uniquingKeysWith: { first, _ in first }
        )
        let items: [SourceMangaItem] = order.compactMap { mangaId in
            guard let manga = byId[mangaId], var item = makeItem(manga) else { return nil }
            item.latestChapterName = newest[mangaId]?.name
            item.latestChapterDate = newest[mangaId]?.date
            return item
        }
        return SourceMangaPage(items: items, hasNextPage: hasNext)
    }

    public func search(query: String, page: Int) async throws -> SourceMangaPage {
        try await list(page: page, extra: [("title", query), ("order[relevance]", "desc")])
    }

    private func list(page: Int, extra: [(String, String)]) async throws -> SourceMangaPage {
        let offset = (page - 1) * pageSize
        guard offset + pageSize <= 10_000 else { return .empty }
        var params: [(String, String)] = [
            ("limit", "\(pageSize)"),
            ("offset", "\(offset)"),
            ("includes[]", "cover_art"),
            ("hasAvailableChapters", "true"),
        ]
        params += contentRatings.map { ("contentRating[]", $0) }
        params += languageFilter.mangaDexLanguages.map { ("availableTranslatedLanguage[]", $0) }
        params += extra

        guard let root = try await http.json(url("/manga", params), userAgent: userAgent) as? [String: Any] else { return .empty }
        let items = root.array("data").compactMap(makeItem)
        let total = root.int("total") ?? 0
        return SourceMangaPage(items: items, hasNextPage: offset + pageSize < min(total, 10_000))
    }

    private func url(_ path: String, _ params: [(String, String)]) -> String {
        let query = params.map { "\(HTTPClient.queryEncode($0.0))=\(HTTPClient.queryEncode($0.1))" }.joined(separator: "&")
        return "\(api)\(path)?\(query)"
    }

    private func makeItem(_ manga: [String: Any]) -> SourceMangaItem? {
        guard let mangaId = manga.string("id"), let attrs = manga.dict("attributes") else { return nil }
        if ["erotica", "pornographic"].contains(attrs.string("contentRating") ?? "") { return nil }
        let titles = allTitles(attrs)
        let languages = (attrs["availableTranslatedLanguages"] as? [Any] ?? [])
            .compactMap { $0 as? String }
            .map(LanguageCode.normalize)
        return SourceMangaItem(
            sourceId: id,
            remoteUrl: mangaId,
            title: preferredTitle(attrs),
            coverUrl: coverURL(mangaId: mangaId, relationships: manga.array("relationships")),
            status: attrs.string("status"),
            languages: languages,
            altTitles: titles,
            genres: genres(attrs),
            hasFullMetadata: true
        )
    }

    /// Tags em inglês; classificação erótica/pornográfica conta como "Adult".
    private func genres(_ attrs: [String: Any]) -> [String] {
        var tags = attrs.array("tags").compactMap { ($0.dict("attributes")?["name"] as? [String: String])?["en"] }
        if ["erotica", "pornographic"].contains(attrs.string("contentRating") ?? "") { tags.append("Adult") }
        return tags
    }

    /// Todos os títulos (principal + alternativos) — essencial para unificar com fontes PT/EN.
    private func allTitles(_ attrs: [String: Any]) -> [String] {
        var titles = Array((attrs["title"] as? [String: String] ?? [:]).values)
        for alt in attrs["altTitles"] as? [[String: String]] ?? [] {
            titles += alt.values
        }
        return titles
    }

    /// Título no idioma do filtro, depois inglês, depois o principal.
    private func preferredTitle(_ attrs: [String: Any]) -> String {
        let main = attrs["title"] as? [String: String] ?? [:]
        let alts = attrs["altTitles"] as? [[String: String]] ?? []
        let wanted: [String]
        switch languageFilter {
        case .portuguese: wanted = ["pt-br", "pt", "en"]
        case .english, .all: wanted = ["en"]
        }
        for lang in wanted {
            if let t = main[lang] { return t }
            if let t = alts.first(where: { $0[lang] != nil })?[lang] { return t }
        }
        return main.values.first ?? alts.first?.values.first ?? "Sem título"
    }

    private func coverURL(mangaId: String, relationships: [[String: Any]]) -> String? {
        guard let file = relationships.first(where: { $0.string("type") == "cover_art" })?.dict("attributes")?.string("fileName") else { return nil }
        return "https://uploads.mangadex.org/covers/\(mangaId)/\(file).256.jpg"
    }

    // MARK: - Detalhes e capítulos (todos os idiomas)

    private func mangaMetadata(remoteUrl: String, includes: [String] = []) async throws -> ([String: Any], [String: Any]) {
        let path = "/manga/\(remoteUrl)"
        let detailURL = includes.isEmpty ? api + path : url(path, includes.map { ("includes[]", $0) })
        guard let root = try await http.json(detailURL, userAgent: userAgent) as? [String: Any],
              let manga = root.dict("data"), let attrs = manga.dict("attributes") else {
            throw HTTPError.parse("os detalhes da obra")
        }
        return (manga, attrs)
    }

    public func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        let (manga, attrs) = try await mangaMetadata(remoteUrl: remoteUrl, includes: ["author", "artist", "cover_art"])
        let relationships = manga.array("relationships")
        func names(_ type: String) -> String? {
            let list = relationships.filter { $0.string("type") == type }.compactMap { $0.dict("attributes")?.string("name") }
            return list.isEmpty ? nil : list.joined(separator: ", ")
        }
        let descriptions = attrs["description"] as? [String: String] ?? [:]
        let description = descriptions["pt-br"] ?? descriptions["en"] ?? descriptions.values.first
        let genres = genres(attrs)
        let statusMap = ["ongoing": 1, "completed": 2, "cancelled": 3, "hiatus": 4]
        let largeCover = coverURL(mangaId: remoteUrl, relationships: relationships)?.replacingOccurrences(of: ".256.jpg", with: ".512.jpg")

        let detail = SourceMangaDetail(
            remoteUrl: remoteUrl,
            title: preferredTitle(attrs),
            author: names("author"),
            artist: names("artist"),
            description: description,
            genres: genres,
            status: statusMap[attrs.string("status") ?? ""] ?? 0,
            coverUrl: largeCover,
            altTitles: allTitles(attrs)
        )
        return (detail, try await fetchChapters(mangaId: remoteUrl))
    }

    /// Atualização da biblioteca: verifica as tags sem carregar relações, depois consulta o feed
    /// no idioma da obra. O feed completo de todos os idiomas pode chegar a vários MB por obra.
    public var supportsRecentChapterList: Bool { true }

    public func fetchChapterList(remoteUrl: String, languages: [String], limit: Int?) async throws -> [SourceChapterItem]? {
        let (_, attrs) = try await mangaMetadata(remoteUrl: remoteUrl)
        guard !ContentFilter.isAdult(genres: genres(attrs)) else { return nil }
        return try await fetchChapters(mangaId: remoteUrl, languages: Self.apiLanguages(languages), recentLimit: limit)
    }

    /// Códigos do MangaDex para os idiomas normalizados ("pt-BR" vira "pt-br" e "pt").
    static func apiLanguages(_ languages: [String]) -> [String] {
        var codes: [String] = []
        for language in languages {
            let lower = language.lowercased()
            let base = LanguageCode.base(language).lowercased()
            var variants = [lower, base]
            if base == "pt" { variants.append("pt-br") }
            if base == "es" { variants.append("es-la") }
            for code in variants where !codes.contains(code) { codes.append(code) }
        }
        return codes
    }

    private func fetchChapters(mangaId: String, languages: [String] = [], recentLimit: Int? = nil) async throws -> [SourceChapterItem] {
        var chapters: [SourceChapterItem] = []
        var offset = 0
        let limit = recentLimit.map { min(max($0, 1), 500) } ?? 500
        while offset < 10_000 {
            var params: [(String, String)] = [
                ("limit", "\(limit)"),
                ("offset", "\(offset)"),
                ("includes[]", "scanlation_group"),
                ("includeExternalUrl", "0"),
                ("includeEmptyPages", "0"),
            ]
            if recentLimit == nil {
                params += [("order[volume]", "desc"), ("order[chapter]", "desc")]
            } else {
                // Um capítulo de número menor pode ter sido publicado depois dos outros.
                params += [("order[publishAt]", "desc")]
            }
            params += contentRatings.map { ("contentRating[]", $0) }
            params += languages.map { ("translatedLanguage[]", $0) }
            let response = try await http.json(url("/manga/\(mangaId)/feed", params), userAgent: userAgent)
            let (data, total) = try Self.chapterFeedPage(response)
            func readingOrder(_ row: [String: Any]) -> (Double, Double) {
                let attrs = row.dict("attributes") ?? [:]
                return (
                    attrs.string("volume").flatMap(Double.init) ?? -1,
                    attrs.string("chapter").flatMap(Double.init) ?? -1
                )
            }
            let ordered = recentLimit == nil ? data : data.sorted { readingOrder($0) > readingOrder($1) }
            for ch in ordered {
                guard let chapterId = ch.string("id"), let attrs = ch.dict("attributes") else { continue }
                if attrs.string("externalUrl") != nil { continue }
                let number = attrs.string("chapter")
                let volume = attrs.string("volume")
                var name = ""
                if let volume, !volume.isEmpty { name += "Vol. \(volume) " }
                name += number.map { "Cap. \($0)" } ?? "Oneshot"
                if let title = attrs.string("title")?.nilIfEmpty { name += ": \(title)" }
                let groups = ch.array("relationships")
                    .filter { $0.string("type") == "scanlation_group" }
                    .compactMap { $0.dict("attributes")?.string("name") }
                chapters.append(SourceChapterItem(
                    remoteUrl: chapterId,
                    name: name,
                    chapterNumber: number.flatMap(Double.init) ?? -1,
                    orderIndex: chapters.count,
                    scanlator: groups.isEmpty ? nil : groups.joined(separator: ", "),
                    uploadDate: attrs.string("publishAt").flatMap(DateParsing.iso),
                    language: LanguageCode.normalize(attrs.string("translatedLanguage") ?? "en"),
                    sourceId: id,
                    mangaRemoteUrl: mangaId
                ))
            }
            offset += limit
            if recentLimit != nil || data.isEmpty || offset >= total { break }
        }
        return chapters
    }

    static func chapterFeedPage(_ response: Any) throws -> ([[String: Any]], Int) {
        guard let root = response as? [String: Any],
              let data = root["data"] as? [[String: Any]],
              let total = root.int("total"), total >= 0 else {
            throw HTTPError.parse("a lista de capítulos do MangaDex")
        }
        return (data, total)
    }

    // MARK: - Páginas

    public func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] {
        guard let root = try await http.json("\(api)/at-home/server/\(chapterRemoteUrl)", userAgent: userAgent) as? [String: Any],
              let server = root.string("baseUrl"),
              let chapter = root.dict("chapter"),
              let hash = chapter.string("hash") else {
            throw HTTPError.parse("as páginas do MangaDex")
        }
        let files = chapter["data"] as? [String] ?? []
        // `dataSaver` traz as mesmas páginas recomprimidas (bem menores); o leitor usa no modo
        // Economia de dados. Só vale se a lista bate página a página com a original.
        let saver = chapter["dataSaver"] as? [String] ?? []
        let hasSaver = saver.count == files.count
        let pages = files.enumerated().map { index, file in
            SourcePageItem(
                pageNumber: index + 1,
                imageUrl: "\(server)/data/\(hash)/\(file)",
                dataSaverUrl: hasSaver ? "\(server)/data-saver/\(hash)/\(saver[index])" : nil
            )
        }
        // O leitor pode pedir a leve sem perder a original quando ela tiver mais pixels.
        for page in pages { PageDataSaver.register(original: page.imageUrl, saver: page.dataSaverUrl) }
        return pages
    }
}
