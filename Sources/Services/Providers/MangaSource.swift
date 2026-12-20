import Foundation

public protocol MangaSource: AnyObject {
    var id: String { get }
    var name: String { get }
    /// Idioma normalizado da fonte ("pt-BR", "en"...) ou "all" para fontes multi-idioma.
    var language: String { get }
    var baseUrl: String { get }
    /// Referer enviado ao baixar capas e páginas desta fonte.
    var imageReferer: String? { get }
    /// A lista limitada pode omitir capítulos antigos.
    var supportsRecentChapterList: Bool { get }
    /// `fetchChapterSummary` custa bem menos que a lista completa.
    var supportsChapterSummary: Bool { get }

    func fetchPopular(page: Int) async throws -> SourceMangaPage
    func fetchLatest(page: Int) async throws -> SourceMangaPage
    func search(query: String, page: Int) async throws -> SourceMangaPage
    func fetchDetails(remoteUrl: String) async throws -> (SourceMangaDetail, [SourceChapterItem])
    /// Só os dados da obra (títulos alternativos, tags, capa), sem a lista de capítulos.
    func fetchMetadata(remoteUrl: String) async throws -> SourceMangaDetail
    /// Lista direcionada para atualização da biblioteca, com o mesmo filtro de conteúdo adulto de `fetchDetails`.
    /// `nil` = a fonte não tem endpoint próprio de capítulos; use `fetchDetails`.
    /// `languages` vazio = todos os idiomas; `limit` pede só os mais recentes quando a API permite
    /// (a lista pode vir parcial: quem chama decide se precisa da completa).
    func fetchChapterList(remoteUrl: String, languages: [String], limit: Int?) async throws -> [SourceChapterItem]?
    /// Total de capítulos e o mais novo, sem a lista. `nil` = a fonte não sabe informar esta obra
    /// (ou ela não passa no filtro de conteúdo adulto); use a lista completa.
    func fetchChapterSummary(remoteUrl: String) async throws -> SourceChapterSummary?
    func fetchPages(chapterRemoteUrl: String, mangaRemoteUrl: String) async throws -> [SourcePageItem]
}

public extension MangaSource {
    var supportsRecentChapterList: Bool { false }
    var supportsChapterSummary: Bool { false }
    var imageReferer: String? { baseUrl.isEmpty ? nil : "\(baseUrl)/" }

    func fetchMetadata(remoteUrl: String) async throws -> SourceMangaDetail {
        try await fetchDetails(remoteUrl: remoteUrl).0
    }

    func fetchChapterList(remoteUrl: String, languages: [String], limit: Int?) async throws -> [SourceChapterItem]? {
        nil
    }

    func fetchChapterSummary(remoteUrl: String) async throws -> SourceChapterSummary? { nil }
}

/// Fontes multi-idioma que se ajustam ao filtro de idioma (ex.: MangaDex, ComicK).
/// Retorna `nil` quando a fonte não deve participar do catálogo para aquele filtro.
public protocol LanguageScopedSource: MangaSource {
    func scoped(to filter: LanguageFilter) -> MangaSource?
}
