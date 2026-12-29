import Foundation

/// Camada de integração da fonte no catálogo próprio.
public enum SourceTier: String, Codable, Hashable, Sendable, Comparable {
    case native
    case platform
    case theme

    private var sortOrder: Int {
        switch self {
        case .native: return 0
        case .platform: return 1
        case .theme: return 2
        }
    }

    public static func < (lhs: SourceTier, rhs: SourceTier) -> Bool {
        lhs.sortOrder < rhs.sortOrder
    }

    public var displayName: String {
        switch self {
        case .native: return "Nativa"
        case .platform: return "Plataforma"
        case .theme: return "Motor"
        }
    }
}

/// Configuração de motor iOS e ajustes específicos de cada site.
public struct SourceEngineConfig: Hashable, Codable, Sendable {
    public let type: String
    // Madara
    public var noAjax: Bool?
    public var chapterMode: String?
    public var mangaSubString: String?
    public var ajaxTemplate: String?
    public var supportsPostId: Bool?
    public var filterNonMangaItems: Bool?
    public var pageSize: Int?
    // MangaThemesia
    public var mangaUrlDirectory: String?
    // ZeistManga
    public var mangaCategory: String?
    public var chapterCategory: String?
    // Iken, PizzaReader
    public var apiUrl: String?
    public var perPage: Int?
    // MangaCatalog: séries do site, pares [nome, caminho]
    public var series: [[String]]?
    // Yiimanga, MMRCMS
    public var searchParam: String?
    public var popularPath: String?
    // MangaHub: acervo do site na API ("m01", "mf01"...)
    public var mangaSource: String?
    // FoolSlide
    public var urlModifier: String?
    // MMRCMS
    public var itemPath: String?
    public var dateFormat: String?
    public var chapterNamePrefix: String?

    public init(
        type: String,
        noAjax: Bool? = nil,
        chapterMode: String? = nil,
        mangaSubString: String? = nil,
        ajaxTemplate: String? = nil,
        supportsPostId: Bool? = nil,
        filterNonMangaItems: Bool? = nil,
        pageSize: Int? = nil,
        mangaUrlDirectory: String? = nil,
        mangaCategory: String? = nil,
        chapterCategory: String? = nil,
        apiUrl: String? = nil,
        perPage: Int? = nil,
        series: [[String]]? = nil,
        searchParam: String? = nil,
        popularPath: String? = nil,
        mangaSource: String? = nil,
        urlModifier: String? = nil,
        itemPath: String? = nil,
        dateFormat: String? = nil,
        chapterNamePrefix: String? = nil
    ) {
        self.type = type
        self.noAjax = noAjax
        self.chapterMode = chapterMode
        self.mangaSubString = mangaSubString
        self.ajaxTemplate = ajaxTemplate
        self.supportsPostId = supportsPostId
        self.filterNonMangaItems = filterNonMangaItems
        self.pageSize = pageSize
        self.mangaUrlDirectory = mangaUrlDirectory
        self.mangaCategory = mangaCategory
        self.chapterCategory = chapterCategory
        self.apiUrl = apiUrl
        self.perPage = perPage
        self.series = series
        self.searchParam = searchParam
        self.popularPath = popularPath
        self.mangaSource = mangaSource
        self.urlModifier = urlModifier
        self.itemPath = itemPath
        self.dateFormat = dateFormat
        self.chapterNamePrefix = chapterNamePrefix
    }
}

/// Definição de uma fonte no catálogo próprio do aplicativo.
public struct SourceDefinition: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let lang: String
    public let baseUrl: String
    public let tier: SourceTier
    public let contentWarning: String
    public let engine: SourceEngineConfig
    public let legacyIds: [String]?
    public let mirrors: [String]?
    public let requiresBaseUrlOverride: Bool?

    public init(
        id: String,
        name: String,
        lang: String,
        baseUrl: String,
        tier: SourceTier = .theme,
        contentWarning: String = "SAFE",
        engine: SourceEngineConfig,
        legacyIds: [String]? = nil,
        mirrors: [String]? = nil,
        requiresBaseUrlOverride: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.lang = lang
        self.baseUrl = baseUrl
        self.tier = tier
        self.contentWarning = contentWarning
        self.engine = engine
        self.legacyIds = legacyIds
        self.mirrors = mirrors
        self.requiresBaseUrlOverride = requiresBaseUrlOverride
    }

    public var normalizedLanguage: String {
        LanguageCode.normalize(lang)
    }

    public var normalizedBaseUrl: String {
        baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
    }

    /// Marcada como +18 no catálogo, ou "MIXED" com nome de site adulto.
    public var isNsfw: Bool {
        contentWarning == "NSFW" || (contentWarning != "SAFE" && ContentFilter.isAdultSourceName(name))
    }

    public var isSafe: Bool {
        contentWarning == "SAFE"
    }

    public func with(baseUrl: String) -> SourceDefinition {
        SourceDefinition(
            id: id,
            name: name,
            lang: lang,
            baseUrl: baseUrl,
            tier: tier,
            contentWarning: contentWarning,
            engine: engine,
            legacyIds: legacyIds,
            mirrors: mirrors,
            requiresBaseUrlOverride: requiresBaseUrlOverride
        )
    }
}

public struct SourceCatalogManifest: Codable, Sendable {
    public let version: Int
    public let generatedAt: String
    public let sources: [SourceDefinition]

    public init(version: Int, generatedAt: String, sources: [SourceDefinition]) {
        self.version = version
        self.generatedAt = generatedAt
        self.sources = sources
    }
}

public enum SourceCatalogLoader {
    private final class BundleAnchor {}

    public static let builtInNativeDefinitions: [SourceDefinition] = [
        SourceDefinition(
            id: "nexustoons",
            name: "NexusToons",
            lang: "pt-BR",
            baseUrl: "https://nexustoons.com",
            tier: .native,
            contentWarning: "SAFE",
            engine: SourceEngineConfig(type: "nexustoons"),
            legacyIds: ["5304928452449566995"]
        ),
        SourceDefinition(
            id: "asurascans",
            name: "Asura Scans",
            lang: "en",
            baseUrl: "https://asurascans.com/comics",
            tier: .native,
            contentWarning: "SAFE",
            engine: SourceEngineConfig(type: "asurascans"),
            legacyIds: ["6247824327199706550"]
        ),
        SourceDefinition(
            id: "mangadex",
            name: "MangaDex",
            lang: "all",
            baseUrl: "https://mangadex.org",
            tier: .native,
            contentWarning: "SAFE",
            engine: SourceEngineConfig(type: "mangadex")
        ),
        SourceDefinition(
            id: "weebcentral",
            name: "Weeb Central",
            lang: "en",
            baseUrl: "https://weebcentral.com",
            tier: .native,
            contentWarning: "SAFE",
            engine: SourceEngineConfig(type: "weebcentral"),
            legacyIds: ["2131019126180322627"]
        ),
    ]

    public static func load(data: Data) throws -> SourceCatalogManifest {
        try JSONDecoder().decode(SourceCatalogManifest.self, from: data)
    }

    /// No app o JSON vai comprimido (fase "Comprimir catálogo de fontes" do projeto); o arquivo cru é aceito também.
    static func bundledData(in bundle: Bundle) -> Data? {
        if let url = bundle.url(forResource: "sources_catalog.json", withExtension: "lzma"),
           let packed = try? Data(contentsOf: url),
           let json = try? (packed as NSData).decompressed(using: .lzma) {
            return json as Data
        }
        return bundle.url(forResource: "sources_catalog", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
    }

    public static func loadBundled(bundle: Bundle = .main) -> SourceCatalogManifest {
        guard let data = bundledData(in: bundle) ?? bundledData(in: Bundle(for: BundleAnchor.self)),
              let manifest = try? load(data: data) else {
            return SourceCatalogManifest(
                version: 1,
                generatedAt: ISO8601DateFormatter().string(from: Date()),
                sources: builtInNativeDefinitions
            )
        }

        // Garante que nenhuma fonte +18 entre no catálogo e que todas as fontes nativas existam
        var merged = manifest.sources.filter { !$0.isNsfw }
        var seenIds = Set(merged.map(\.id))
        for native in builtInNativeDefinitions where !native.isNsfw && seenIds.insert(native.id).inserted {
            merged.append(native)
        }
        return SourceCatalogManifest(version: manifest.version, generatedAt: manifest.generatedAt, sources: merged)
    }
}
