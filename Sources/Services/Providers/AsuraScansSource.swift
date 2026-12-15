import Foundation

/// Asura Scans — fonte nativa integrada diretamente à API oficial (`api.asurascans.com`).
public final class AsuraScansSource: MangaSource {
    public let id: String = "asurascans"
    public let name: String = "Asura Scans"
    public let language: String = "en"
    public let baseUrl: String

    private let apiBaseUrl: String
    private let pageSize = 20
    private let http = HTTPClient.shared

    private static let slugTokenRegex = try! NSRegularExpression(
        pattern: #"-[0-9a-f]{8}$"#,
        options: .caseInsensitive
    )

    public init(
        baseUrl: String = "https://asurascans.com/comics",
        apiBaseUrl: String = "https://api.asurascans.com"
    ) {
        self.baseUrl = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
        self.apiBaseUrl = apiBaseUrl.hasSuffix("/") ? String(apiBaseUrl.dropLast()) : apiBaseUrl
    }

    private var siteOrigin: String {
        if let comps = URLComponents(string: baseUrl),
           let scheme = comps.scheme,
           let host = comps.host {
            let port = comps.port.map { ":\($0)" } ?? ""
            return "\(scheme)://\(host)\(port)"
        }
        return "https://asurascans.com"
    }

    public var imageReferer: String? { "\(siteOrigin)/" }

    private var headers: [String: String] {
        ["Origin": siteOrigin, "Referer": "\(siteOrigin)/"]
    }

    // MARK: - Catálogo

    public func fetchPopular(page: Int) async throws -> SourceMangaPage {
        try await list(page: page, sort: "popular", search: nil)
    }

    public func fetchLatest(page: Int) async throws -> SourceMangaPage {
        try await list(page: page, sort: "latest", search: nil)
    }

    public func search(query: String, page: Int) async throws -> SourceMangaPage {
        let q = query.trimmed
        guard !q.isEmpty else { return .empty }
        return try await list(page: page, sort: "popular", search: q)
    }

    private func list(page: Int, sort: String, search: String?) async throws -> SourceMangaPage {
        guard page >= 1 else { return .empty }
        let offset = (page - 1) * pageSize
        var url = "\(apiBaseUrl)/api/series?sort=\(HTTPClient.queryEncode(sort))&order=desc&limit=\(pageSize)&offset=\(offset)"
        if let search, !search.isEmpty {
            url += "&search=\(HTTPClient.queryEncode(search))"
        }
        guard let json = try await http.json(url, headers: headers) as? [String: Any] else {
            return .empty
        }
        return parseListPage(json, page: page)
    }

    func parseListPage(_ root: [String: Any], page: Int, now: Date = Date()) -> SourceMangaPage {
        let items: [SourceMangaItem] = root.array("data").compactMap { entry in
            guard let slug = entry.string("slug")?.trimmed.nilIfEmpty,
                  let title = entry.string("title")?.trimmed.nilIfEmpty else {
                return nil
            }
            let altTitles = Self.uniqueStrings(
                Self.stringArray(entry["alt_titles"]) + Self.stringArray(entry["alternative_titles"])
            )
            let genres = Self.extractGenres(from: entry)
            let rawLatest = entry.array("latest_chapters")
            let unlocked = rawLatest.filter { !Self.isLockedChapter($0, now: now) }
            let newest = unlocked.max { lhs, rhs in
                let lNum = Self.chapterNumberValue(lhs) ?? -1
                let rNum = Self.chapterNumberValue(rhs) ?? -1
                if lNum != rNum { return lNum < rNum }
                return (Self.chapterDate(lhs) ?? .distantPast) < (Self.chapterDate(rhs) ?? .distantPast)
            }
            let latestChapterName = newest.flatMap { Self.shortChapterName($0) }
            let latestChapterDate = newest.flatMap(Self.chapterDate)
                ?? ((rawLatest.isEmpty || newest != nil) ? Self.validDate(entry.string("last_chapter_at")) : nil)

            return SourceMangaItem(
                sourceId: id,
                remoteUrl: slug,
                title: title,
                coverUrl: (entry.string("cover") ?? entry.string("cover_url"))?.trimmed.nilIfEmpty,
                status: entry.string("status")?.trimmed.nilIfEmpty,
                languages: [language],
                altTitles: altTitles,
                genres: genres,
                hasFullMetadata: !altTitles.isEmpty,
                latestChapterName: latestChapterName,
                latestChapterDate: latestChapterDate
            )
        }

        let meta = root.dict("meta")
        let hasMore: Bool
        if let explicitHasMore = meta?["has_more"] as? Bool {
            hasMore = explicitHasMore
        } else if let total = meta?.int("total") {
            let perPage = max(meta?.int("per_page") ?? pageSize, 1)
            hasMore = page * perPage < total
        } else {
            hasMore = items.count >= pageSize
        }
        return SourceMangaPage(items: items, hasNextPage: hasMore && !items.isEmpty)
    }

    // MARK: - Detalhes e capítulos

    public func fetchMetadata(remoteUrl: String) async throws -> SourceMangaDetail {
        let slug = Self.normalizeSlug(remoteUrl)
        guard !slug.isEmpty else { throw HTTPError.badURL(remoteUrl) }
        guard let root = try await http.json(
            "\(apiBaseUrl)/api/series/\(HTTPClient.queryEncode(slug))",
            headers: headers
        ) as? [String: Any] else {
            throw HTTPError.parse("os detalhes da obra")
        }
        return try parseDetail(root, remoteUrl: remoteUrl)
    }

    public func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem]) {
        async let detail = fetchMetadata(remoteUrl: remoteUrl)
        async let chapters = fetchChapters(remoteUrl: remoteUrl)
        return (try await detail, try await chapters)
    }

    private func fetchChapters(remoteUrl: String) async throws -> [SourceChapterItem] {
        let slug = Self.normalizeSlug(remoteUrl)
        guard !slug.isEmpty else { throw HTTPError.badURL(remoteUrl) }
        guard let root = try await http.json(
            "\(apiBaseUrl)/api/series/\(HTTPClient.queryEncode(slug))/chapters",
            headers: headers
        ) as? [String: Any] else {
            throw HTTPError.parse("a lista de capítulos")
        }
        return parseChapters(root, mangaRemoteUrl: remoteUrl)
    }

    func parseDetail(_ root: [String: Any], remoteUrl: String) throws -> SourceMangaDetail {
        let series = root.dict("series") ?? root.dict("data") ?? root
        guard let title = series.string("title")?.trimmed.nilIfEmpty else {
            throw HTTPError.parse("os detalhes da obra")
        }
        let altTitles = Self.uniqueStrings(
            Self.stringArray(series["alt_titles"]) + Self.stringArray(series["alternative_titles"])
        )
        let description = series.string("description")?.trimmed.nilIfEmpty.flatMap { raw in
            HTMLDocument(html: "<div>\(raw)</div>", url: nil)?.first("//div")?.text.trimmed.nilIfEmpty ?? raw
        }
        return SourceMangaDetail(
            remoteUrl: remoteUrl,
            title: title,
            author: series.string("author")?.trimmed.nilIfEmpty,
            artist: series.string("artist")?.trimmed.nilIfEmpty,
            description: description,
            genres: Self.extractGenres(from: series),
            status: StatusParser.parse(series.string("status")),
            coverUrl: (series.string("cover") ?? series.string("cover_url"))?.trimmed.nilIfEmpty,
            altTitles: altTitles
        )
    }

    func parseChapters(_ root: [String: Any], mangaRemoteUrl: String, now: Date = Date()) -> [SourceChapterItem] {
        let list = root.array("data").isEmpty ? root.array("chapters") : root.array("data")
        var chapters: [SourceChapterItem] = []
        for entry in list {
            guard !Self.isLockedChapter(entry, now: now) else { continue }
            let number = Self.chapterNumberValue(entry)
            let formatted = number.map(Self.formatChapterNumber)
            guard let chapterSlug = entry.string("slug")?.trimmed.nilIfEmpty ?? formatted.map({ "chapter-\($0)" }) else {
                continue
            }
            var name = formatted.map { "Chapter \($0)" } ?? chapterSlug
            if let chTitle = entry.string("title")?.trimmed.nilIfEmpty {
                name += ": \(chTitle)"
            }
            chapters.append(
                SourceChapterItem(
                    remoteUrl: chapterSlug,
                    name: name,
                    chapterNumber: number ?? ChapterNumberParser.parse(name),
                    orderIndex: chapters.count,
                    scanlator: "Asura Scans",
                    uploadDate: Self.chapterDate(entry),
                    language: language,
                    sourceId: id,
                    mangaRemoteUrl: mangaRemoteUrl
                )
            )
        }
        return chapters
    }

    // MARK: - Páginas

    public func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem] {
        let seriesSlug = Self.normalizeSlug(mangaRemoteUrl)
        let chapterSlug = Self.normalizeChapterSlug(chapterRemoteUrl)
        guard !seriesSlug.isEmpty, !chapterSlug.isEmpty else {
            throw HTTPError.badURL(chapterRemoteUrl)
        }
        let url = "\(apiBaseUrl)/api/series/\(HTTPClient.queryEncode(seriesSlug))/chapters/\(HTTPClient.queryEncode(chapterSlug))"
        guard let root = try await http.json(url, headers: headers) as? [String: Any] else {
            throw HTTPError.parse("as páginas da Asura Scans")
        }
        return try parsePages(root)
    }

    func parsePages(_ root: [String: Any]) throws -> [SourcePageItem] {
        let data = root.dict("data") ?? root
        if (data["is_locked"] as? Bool) == true {
            throw HTTPError.parse("as páginas: capítulo bloqueado em acesso antecipado na Asura Scans")
        }
        let rawPages = data.dict("chapter").map { $0.array("pages") } ?? data.array("pages")
        var items: [SourcePageItem] = []
        for entry in rawPages {
            guard let imgUrl = (entry.string("url") ?? entry.string("image"))?.trimmed.nilIfEmpty else { continue }
            items.append(
                SourcePageItem(
                    pageNumber: items.count + 1,
                    imageUrl: imgUrl,
                    width: entry.int("width"),
                    height: entry.int("height"),
                    referer: imageReferer
                )
            )
        }
        guard !items.isEmpty else {
            throw HTTPError.parse("as páginas da Asura Scans")
        }
        return items
    }

    // MARK: - Helpers

    static func normalizeSlug(_ remoteUrl: String) -> String {
        let trimmed = remoteUrl.trimmed
        guard !trimmed.isEmpty else { return "" }
        guard trimmed.contains("/") || trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") else {
            return trimmed
        }
        let path = URLComponents(string: trimmed)?.path ?? trimmed
        let segments = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        var slug: String?
        if let idx = segments.firstIndex(where: { $0 == "comics" || $0 == "series" }), idx + 1 < segments.count {
            slug = segments[idx + 1]
        } else {
            slug = segments.last
        }
        guard let candidate = slug?.trimmed, !candidate.isEmpty else { return "" }
        let range = NSRange(candidate.startIndex..., in: candidate)
        return slugTokenRegex.stringByReplacingMatches(in: candidate, range: range, withTemplate: "")
    }

    static func normalizeChapterSlug(_ remoteUrl: String) -> String {
        let trimmed = remoteUrl.trimmed
        guard !trimmed.isEmpty else { return "" }
        guard trimmed.contains("/") || trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") else {
            return trimmed
        }
        let path = URLComponents(string: trimmed)?.path ?? trimmed
        let segments = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        if let idx = segments.firstIndex(where: { $0 == "chapters" || $0 == "chapter" }), idx + 1 < segments.count {
            return segments[idx + 1]
        }
        return segments.last ?? trimmed
    }

    static func isLockedChapter(_ chapter: [String: Any], now: Date = Date()) -> Bool {
        if (chapter["is_premium"] as? Bool) == true { return true }
        if let until = validDate(chapter.string("early_access_until")), until > now { return true }
        return false
    }

    private static func chapterNumberValue(_ chapter: [String: Any]) -> Double? {
        if let n = chapter["number"] as? NSNumber { return n.doubleValue }
        if let s = chapter.string("number")?.trimmed.nilIfEmpty { return Double(s) }
        return nil
    }

    private static func formatChapterNumber(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(value)
    }

    private static func shortChapterName(_ chapter: [String: Any]) -> String? {
        if let number = chapterNumberValue(chapter) {
            return "Cap. \(formatChapterNumber(number))"
        }
        return chapter.string("title")?.trimmed.nilIfEmpty ?? chapter.string("slug")?.trimmed.nilIfEmpty
    }

    private static func chapterDate(_ chapter: [String: Any]) -> Date? {
        validDate(chapter.string("published_at")) ?? validDate(chapter.string("created_at"))
    }

    private static func validDate(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmed.nilIfEmpty,
              let date = DateParsing.iso(raw),
              date.timeIntervalSince1970 > 0 else {
            return nil
        }
        return date
    }

    private static func extractGenres(from entry: [String: Any]) -> [String] {
        var result = entry.array("genres").compactMap { $0.string("name")?.trimmed.nilIfEmpty }
        if let rawType = entry.string("type")?.trimmed.nilIfEmpty {
            let formattedType = rawType.prefix(1).uppercased() + rawType.dropFirst().lowercased()
            if !result.contains(where: { $0.caseInsensitiveCompare(formattedType) == .orderedSame }) {
                result.append(formattedType)
            }
        }
        let flaggedAdult = (entry["is_nsfw"] as? Bool) == true
            || (entry["nsfw"] as? Bool) == true
            || (entry["is_adult"] as? Bool) == true
            || (entry["adult"] as? Bool) == true
            || (entry["is_18"] as? Bool) == true
            || [entry.string("content_rating"), entry.string("rating")]
                .compactMap { $0?.trimmed.nilIfEmpty }
                .contains { ContentFilter.isAdultTag($0) }
        if flaggedAdult {
            result.append("Adult")
        }
        return uniqueStrings(result)
    }

    private static func stringArray(_ raw: Any?) -> [String] {
        (raw as? [Any] ?? []).compactMap { ($0 as? String)?.trimmed.nilIfEmpty }
    }

    private static func uniqueStrings(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { item in
            let key = item.lowercased()
            return !item.isEmpty && seen.insert(key).inserted
        }
    }
}
