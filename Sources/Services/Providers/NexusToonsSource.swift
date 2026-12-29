// Fora do binário enquanto NEXUS_INTEGRATION não estiver definido (build do TestFlight sem sincronização nem cifra própria).
#if NEXUS_INTEGRATION
import Foundation

/// NexusToons — fonte nativa com API própria e respostas cifradas (OrionCrypto).
public final class NexusToonsSource: MangaSource {
    public let id: String = "nexustoons"
    public let name: String = "NexusToons"
    public let language: String = "pt-BR"
    public let baseUrl: String

    private let pageSize = 20
    private let http: HTTPClient
    private let crypto = OrionCrypto.shared

    public init(baseUrl: String = "https://nexustoons.com", http: HTTPClient = .shared) {
        self.baseUrl = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
        self.http = http
    }

    private var headers: [String: String] { ["Referer": "\(baseUrl)/"] }

    public func fetchPopular(page: Int) async throws -> SourceMangaPage {
        try await list("\(baseUrl)/api/mangas?page=\(page)&limit=\(pageSize)&sortBy=views&sortOrder=desc")
    }

    public func fetchLatest(page: Int) async throws -> SourceMangaPage {
        try await list("\(baseUrl)/api/mangas?page=\(page)&limit=\(pageSize)&sortBy=lastChapterAt&sortOrder=desc")
    }

    public func search(query: String, page: Int) async throws -> SourceMangaPage {
        try await list("\(baseUrl)/api/mangas?search=\(HTTPClient.queryEncode(query))&page=\(page)&limit=\(pageSize)")
    }

    private func list(_ url: String) async throws -> SourceMangaPage {
        guard let json = try await http.json(url, headers: headers) as? [String: Any] else { return .empty }
        let rawItems = json.array("data")
        // Quando a Nexus expuser `coverMini` (como já expõe `avatarMini`), a grade passa a usar
        // essa miniatura sem mudar a capa original guardada no cache. Hoje o campo não existe.
        for item in rawItems {
            guard let cover = item.string("coverImage"), let mini = item.string("coverMini") else { continue }
            CoverURLOptimizer.registerThumbnail(mini, for: cover)
        }
        let items: [SourceMangaItem] = rawItems.compactMap { item in
            guard let slug = item.string("slug"), let title = item.string("title") else { return nil }
            let genres = Self.genres(item)
            guard !ContentFilter.isAdult(genres: genres) else { return nil }
            return SourceMangaItem(
                sourceId: id,
                remoteUrl: slug,
                title: title,
                coverUrl: item.string("coverImage"),
                status: item.string("status"),
                languages: [language],
                altTitles: Self.alternativeTitles(item["alternativeTitles"]),
                genres: genres,
                hasFullMetadata: true,
                latestChapterName: Self.latestChapterName(item),
                latestChapterDate: item.string("lastChapterAt").flatMap(DateParsing.iso)
            )
        }
        let page = json.int("page") ?? 1
        let pages = json.int("pages") ?? page
        return SourceMangaPage(items: items, hasNextPage: page < pages && !rawItems.isEmpty)
    }

    /// A listagem traz os últimos capítulos (`chapters`): o mais novo é o de maior número.
    private static func latestChapterName(_ manga: [String: Any]) -> String? {
        let numbers = manga.array("chapters").compactMap { $0.string("number") }
        guard let newest = numbers.max(by: { (Double($0) ?? -1) < (Double($1) ?? -1) }) else { return nil }
        return "Cap. \(newest)"
    }

    /// Categorias: na listagem vêm como `{category: {name}}`, nos detalhes como `{name}`.
    /// Obras/categorias marcadas `isNsfw` contam como conteúdo adulto.
    private static func genres(_ manga: [String: Any]) -> [String] {
        var names: [String] = []
        var adult = (manga["isNsfw"] as? Bool) == true
        for entry in manga.array("categories") {
            let category = entry.dict("category") ?? entry
            if let name = category.string("name") { names.append(name) }
            if (category["isNsfw"] as? Bool) == true { adult = true }
        }
        if adult { names.append("Adulto") }
        return names
    }
    
    /// `alternativeTitles` vem como string: JSON `[{"lang":"en","title":"..."}]`, JSON de strings
    /// ou texto simples separado por vírgulas.
    private static func alternativeTitles(_ raw: Any?) -> [String] {
        func titles(from value: Any) -> [String]? {
            if let list = value as? [String] { return list }
            if let list = value as? [[String: Any]] { return list.compactMap { $0.string("title") } }
            return nil
        }
        if let raw, let list = titles(from: raw) { return list.filter { !$0.trimmed.isEmpty } }
        guard let text = (raw as? String)?.nilIfEmpty else { return [] }
        if text.hasPrefix("["), let data = text.data(using: .utf8) {
            // JSON malformado não deve virar fragmentos de título
            guard let json = try? JSONSerialization.jsonObject(with: data), let list = titles(from: json) else { return [] }
            return list.filter { !$0.trimmed.isEmpty }
        }
        return text.split(whereSeparator: { ",;|\n".contains($0) }).map { String($0).trimmed }.filter { !$0.isEmpty }
    }

    public func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        guard let envelope = try await http.json("\(baseUrl)/api/manga/\(remoteUrl)", headers: headers) as? [String: Any] else {
            throw HTTPError.parse("os detalhes da obra")
        }
        let manga: [String: Any]
        if envelope["d"] != nil {
            let decrypted = try crypto.decryptEnvelope(json: envelope)
            guard let obj = try? JSONSerialization.jsonObject(with: decrypted) as? [String: Any] else {
                throw HTTPError.parse("os detalhes da obra")
            }
            manga = obj
        } else {
            manga = envelope
        }

        if let cover = manga.string("coverImage"), let mini = manga.string("coverMini") {
            CoverURLOptimizer.registerThumbnail(mini, for: cover)
        }
        let genres = Self.genres(manga)
        let detail = SourceMangaDetail(
            remoteUrl: remoteUrl,
            title: manga.string("title") ?? remoteUrl,
            author: manga.string("author")?.nilIfEmpty,
            artist: manga.string("artist")?.nilIfEmpty,
            description: manga.string("description"),
            genres: genres,
            status: StatusParser.parse(manga.string("status")),
            coverUrl: manga.string("coverImage"),
            altTitles: Self.alternativeTitles(manga["alternativeTitles"])
        )

        let chapters: [SourceChapterItem] = manga.array("chapters").enumerated().compactMap { idx, ch in
            chapter(ch, index: idx, remoteUrl: remoteUrl)
        }
        return (detail, chapters)
    }

    private func chapter(_ ch: [String: Any], index: Int, remoteUrl: String) -> SourceChapterItem? {
        guard let chId = ch.string("id") else { return nil }
        let number = ch.string("number") ?? "\(index + 1)"
        var name = "Capítulo \(number)"
        if let title = ch.string("title")?.nilIfEmpty { name += ": \(title)" }
        return SourceChapterItem(
            remoteUrl: chId,
            name: name,
            chapterNumber: Double(number) ?? ChapterNumberParser.parse(name),
            orderIndex: index,
            scanlator: "NexusToons",
            uploadDate: ch.string("createdAt").flatMap(DateParsing.iso),
            language: language,
            sourceId: id,
            mangaRemoteUrl: remoteUrl
        )
    }

    /// Só os mais recentes: a busca devolve, em ~1–3 KB por obra, os últimos capítulos de cada uma.
    /// Os detalhes trazem a lista inteira cifrada (de 100 KB a mais de 1,5 MB numa obra longa).
    /// Sem o pedido de "só os mais recentes", ou se a busca não achar a obra, usa os detalhes.
    public var supportsRecentChapterList: Bool { true }

    public func fetchChapterList(remoteUrl: String, languages: [String], limit: Int?) async throws -> [SourceChapterItem]? {
        guard limit != nil, let item = try await listing(remoteUrl: remoteUrl) else { return nil }
        // Mais novo primeiro, como nos detalhes.
        let latest = item.array("chapters").sorted {
            ($0.string("createdAt") ?? "", Double($0.string("number") ?? "") ?? -1)
                > ($1.string("createdAt") ?? "", Double($1.string("number") ?? "") ?? -1)
        }
        let chapters = latest.enumerated().compactMap { chapter($1, index: $0, remoteUrl: remoteUrl) }
        return chapters.isEmpty ? nil : chapters
    }

    /// A mesma listagem diz quantos capítulos a obra tem (`chapterCount`), mesmo trazendo só os últimos.
    public var supportsChapterSummary: Bool { true }

    public func fetchChapterSummary(remoteUrl: String) async throws -> SourceChapterSummary? {
        guard let item = try await listing(remoteUrl: remoteUrl),
              let count = item.int("chapterCount"), count > 0 else { return nil }
        let uploads = item.array("chapters").compactMap { $0.string("createdAt").flatMap(DateParsing.iso) }
        // Nome e data iguais aos de `fetchLatest`, para o sinal de "Recentes" ser comparável.
        return SourceChapterSummary(
            chapterCount: count,
            latestChapterName: Self.latestChapterName(item),
            latestChapterDate: item.string("lastChapterAt").flatMap(DateParsing.iso),
            newestUpload: uploads.max()
        )
    }

    /// Item da obra na busca (~2 KB), ou nil se a busca não a achar ou ela for adulta.
    private func listing(remoteUrl: String) async throws -> [String: Any]? {
        let query = remoteUrl.replacingOccurrences(of: "-", with: " ")
        guard let json = try await http.json(
            "\(baseUrl)/api/mangas?search=\(HTTPClient.queryEncode(query))&page=1&limit=3", headers: headers
        ) as? [String: Any],
            let item = json.array("data").first(where: { $0.string("slug") == remoteUrl }),
            !ContentFilter.isAdult(genres: Self.genres(item)) else { return nil }
        return item
    }

    public func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] {
        let referer = "\(baseUrl)/ler/\(mangaRemoteUrl)/\(chapterRemoteUrl)"
        guard let envelope = try await http.json("\(baseUrl)/api/chapter/\(chapterRemoteUrl)", headers: ["Referer": referer]) as? [String: Any] else {
            throw HTTPError.parse("as páginas")
        }
        let json: [String: Any]
        if envelope["d"] != nil {
            let decrypted = try crypto.decryptEnvelope(json: envelope)
            json = (try? JSONSerialization.jsonObject(with: decrypted) as? [String: Any]) ?? [:]
        } else {
            json = envelope
        }
        return json.array("pages").enumerated().compactMap { index, p in
            guard let imgUrl = p.string("imageUrl") else { return nil }
            return SourcePageItem(pageNumber: p.int("pageNumber") ?? (index + 1), imageUrl: imgUrl, referer: "\(baseUrl)/")
        }
    }
}
#endif
