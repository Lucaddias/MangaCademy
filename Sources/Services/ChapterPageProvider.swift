import Foundation

/// De onde vêm as páginas de um capítulo: primeiro o que já está baixado no aparelho,
/// depois a fonte na internet.
@MainActor
enum ChapterPageProvider {
    enum Failure: LocalizedError {
        case sourceUnavailable
        case empty(String)

        var errorDescription: String? {
            switch self {
            case .sourceUnavailable: return "Capítulo ou fonte indisponível"
            case .empty(let source): return "Nenhuma página encontrada neste capítulo (\(source))."
            }
        }
    }

    /// Com `dataSaver`, usa a versão leve das páginas quando a fonte oferece (o que já está
    /// baixado no aparelho continua sendo usado como está, sem rede).
    static func pages(
        for chapter: SourceChapterItem,
        mangaId: String,
        dataSaver: Bool = false,
        source suppliedSource: MangaSource? = nil
    ) async throws -> [SourcePageItem] {
        if let local = DownloadStore.shared.downloadedPages(for: chapter, mangaId: mangaId), !local.isEmpty {
            return local
        }
        guard let source = suppliedSource ?? SourceRouter.shared.getSource(id: chapter.sourceId) else { throw Failure.sourceUnavailable }
        let fetched = try await source.fetchPages(chapterRemoteUrl: chapter.remoteUrl, mangaRemoteUrl: chapter.mangaRemoteUrl)
        guard !fetched.isEmpty else { throw Failure.empty(source.name) }
        // Depois que uma página prova que a leve foi limitada a 1080 px, o capítulo inteiro volta
        // à original: baixar a leve só para descartá-la custaria bytes e tempo duas vezes.
        let canUseSaver = dataSaver && fetched.allSatisfy { !PageDataSaver.isHighResolution($0.imageUrl) }
        let pages = canUseSaver ? fetched.map(\.preferringDataSaver) : fetched
        // Registra as duas URLs no capítulo: se a leve precisar ser trocada pela original, o
        // download continua contado como página (não como capa) e reaproveita o cache do capítulo.
        cache(fetched + pages, of: chapter)
        return pages
    }

    /// Páginas da internet ficam na pasta temporária do capítulo.
    private static func cache(_ pages: [SourcePageItem], of chapter: SourceChapterItem) {
        // Páginas da Fonte Local já estão no aparelho.
        let urls = pages.map(\.imageUrl).filter { !$0.hasPrefix("file:") }
        guard !urls.isEmpty else { return }
        let key = ChapterPageCache.key(for: chapter)
        ChapterPageCache.shared.assign(urls: urls, to: key)
    }
}

/// Mapeamento em memória entre a página original do MangaDex e a variante `data-saver`.
///
/// O MangaDex limita a variante leve a 1080 px de largura. Quando a original tem no máximo essa
/// largura, a leve tem as mesmas dimensões e só troca o codec; quando a original é maior, o leitor
/// sobe para ela e guarda o chapítulo na lista de "alta resolução" para não pagar duas vezes.
enum PageDataSaver {
    static let maxSaverWidth = 1080

    private static let lock = NSLock()
    private static var savers: [String: String] = [:]
    private static var originals: [String: String] = [:]
    private static var highResolution = Set<String>()
    private static let maxMappings = 4_096
    private static let maxHighResolution = 512

    static func register(original: String, saver: String?) {
        guard let saver, saver != original,
              let originalURL = URL(string: original), let saverURL = URL(string: saver),
              originalURL.scheme?.lowercased() == "https", saverURL.scheme?.lowercased() == "https",
              let originalHost = originalURL.host?.lowercased(),
              let saverHost = saverURL.host?.lowercased(),
              originalHost.hasSuffix("mangadex.network"), saverHost.hasSuffix("mangadex.network") else { return }
        lock.withLock {
            if savers.count >= maxMappings {
                savers.removeAll(keepingCapacity: true)
                originals.removeAll(keepingCapacity: true)
            }
            savers[original] = saver
            originals[saver] = original
        }
    }

    static func unregister(original: String) {
        lock.withLock {
            if let saver = savers.removeValue(forKey: original) { originals.removeValue(forKey: saver) }
        }
    }

    static func saver(for original: String) -> String? { lock.withLock { savers[original] } }
    static func original(for saver: String) -> String? { lock.withLock { originals[saver] } }

    /// Depois que a primeira página prova que as originais passam de 1080 px, as próximas vão
    /// direto à original.
    static func markHighResolution(_ original: String) {
        lock.withLock {
            if highResolution.count >= maxHighResolution { highResolution.removeAll(keepingCapacity: true) }
            highResolution.insert(original)
        }
    }

    static func isHighResolution(_ original: String) -> Bool {
        lock.withLock { highResolution.contains(original) }
    }

    static func reset() {
        lock.withLock {
            savers.removeAll(keepingCapacity: true)
            originals.removeAll(keepingCapacity: true)
            highResolution.removeAll(keepingCapacity: true)
        }
    }
}

/// Capas escolhidas pelo usuário, em Application Support/Covers.
enum CustomCoverStore {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Grava a capa e devolve o nome do arquivo (para `Manga.customCoverPath`).
    static func save(_ data: Data) -> String? {
        let name = "\(UUID().uuidString).jpg"
        do {
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    static func url(for name: String?) -> URL? {
        guard let name, !name.isEmpty else { return nil }
        return directory.appendingPathComponent(name)
    }

    static func remove(_ name: String?) {
        guard let url = url(for: name) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
