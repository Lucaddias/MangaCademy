import Foundation
import CryptoKit
import ImageIO
import CoreGraphics

/// Bytes das imagens baixadas, em disco. Compartilhado entre a grade (ImageCache) e a
/// impressão digital das capas, para cada capa ser baixada uma vez só.
/// Capas e imagens soltas ficam em `Caches/MangaImageCache` (até `coverLimit`); páginas de
/// capítulos registrados no `ChapterPageCache` vão para a pasta do capítulo.
public final class ImageDiskStore: @unchecked Sendable {
    public static let shared = ImageDiskStore()

    public let directory: URL
    /// Teto do cache de capas: `trim()` apaga as usadas há mais tempo até ficar abaixo dele.
    public let coverLimit: Int64
    public let chapters: ChapterPageCache
    private let fm = FileManager.default
    private let inFlightLock = NSLock()
    private var inFlight: [String: Task<Data?, Never>] = [:]

    public init(directory: URL? = nil, coverLimit: Int64 = 150 * 1024 * 1024, chapters: ChapterPageCache = .shared) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MangaImageCache", isDirectory: true)
        self.directory = base
        self.coverLimit = coverLimit
        self.chapters = chapters
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
    }

    /// Chave estável entre execuções (`hashValue` muda a cada abertura do app).
    public func path(for urlString: String) -> URL {
        let digest = SHA256.hash(data: Data(urlString.utf8))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined())
    }

    public func data(for urlString: String) -> Data? {
        if chapters.isRegistered(urlString) { return chapters.data(for: urlString) }
        let file = path(for: urlString)
        guard let data = try? Data(contentsOf: file) else { return nil }
        // A data de modificação marca o último uso, para o `trim()` apagar as mais antigas.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    public func store(_ data: Data, for urlString: String) {
        if chapters.store(data, for: urlString) { return }
        try? data.write(to: path(for: urlString), options: .atomic)
    }

    private func inFlightKey(urlString: String, referer: String?) -> String {
        "\(urlString)\n\(referer ?? "")"
    }

    public func remove(_ urlString: String) {
        let thumbnailKey = Self.storageKey(urlString, variant: .coverThumbnail)
        inFlightLock.withLock {
            let prefixes = [urlString + "\n", thumbnailKey + "\n"]
            inFlight = inFlight.filter { entry in !prefixes.contains(where: entry.key.hasPrefix) }
        }
        try? fm.removeItem(at: path(for: urlString))
        try? fm.removeItem(at: path(for: thumbnailKey))
    }

    /// Apaga capas e páginas lidas (os downloads ficam).
    public func clear() {
        inFlightLock.withLock { inFlight.removeAll() }
        try? fm.removeItem(at: directory)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        chapters.clear()
    }

    /// Espaço ocupado pelas capas, em bytes.
    public var coverSize: Int64 {
        coverFiles().reduce(0) { $0 + $1.size }
    }

    /// Apaga as capas usadas há mais tempo até o cache ficar abaixo de `coverLimit`.
    public func trim() {
        let files = coverFiles().sorted { $0.date < $1.date }
        var total = files.reduce(0) { $0 + $1.size }
        for file in files where total > coverLimit {
            try? fm.removeItem(at: file.url)
            total -= file.size
        }
    }

    private func coverFiles() -> [(url: URL, date: Date, size: Int64)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, Int64(values.fileSize ?? 0))
        }
    }

    /// Até esta versão, `MangaImageCache` misturava capas e todas as páginas lidas, sem limite.
    /// Na primeira abertura depois da atualização ele recomeça vazio (uma vez só).
    public func migrateLegacyCache(defaults: UserDefaults = .standard) {
        let flag = "imageCache.chapterPagesSplit"
        guard !defaults.bool(forKey: flag) else { return }
        defaults.set(true, forKey: flag)
        // Renomear é instantâneo; apagar milhares de páginas fica para segundo plano.
        let old = directory.deletingLastPathComponent()
            .appendingPathComponent("\(directory.lastPathComponent)-old-\(UUID().uuidString)", isDirectory: true)
        if (try? fm.moveItem(at: directory, to: old)) != nil {
            DispatchQueue.global(qos: .background).async { try? FileManager.default.removeItem(at: old) }
        } else {
            try? fm.removeItem(at: directory)
        }
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Miniaturas e quadros de GIF ficam separados dos arquivos originais.
    public static func storageKey(_ urlString: String, variant: ImageVariant) -> String {
        variant == .coverThumbnail ? urlString + "#miniatura" : urlString
    }

    /// Baixa (ou lê do disco) os bytes de uma imagem. Coalesce requisições concorrentes da mesma URL.
    /// Capas pedem a miniatura do servidor quando há e voltam à original se ela falhar.
    public func fetch(urlString: String, referer: String?, variant: ImageVariant = .original) async -> Data? {
        let registration = chapters.registration(for: urlString)
        let usesThumbnail = registration == nil && variant == .coverThumbnail
        let storageKey = usesThumbnail ? Self.storageKey(urlString, variant: variant) : urlString
        if let cached = data(for: storageKey) ?? (usesThumbnail ? data(for: urlString) : nil) { return cached }
        guard let url = URL(string: urlString) else { return nil }
        // Páginas baixadas e da Fonte Local já estão no aparelho.
        if url.isFileURL { return try? Data(contentsOf: url) }
        let thumbnail = usesThumbnail
            ? CoverURLOptimizer.thumbnail(for: urlString).flatMap(URL.init(string:)) : nil
        let category: NetworkCategory = registration == nil ? .cover : .page
        let key = inFlightKey(urlString: storageKey, referer: referer)
        let task: Task<Data?, Never> = inFlightLock.withLock {
            if let existing = inFlight[key] {
                return existing
            }
            if let cached = data(for: storageKey) ?? (usesThumbnail ? data(for: urlString) : nil) {
                return Task<Data?, Never> { cached }
            }
            let newTask = Task.detached(priority: .userInitiated) { [self] () -> Data? in
                defer {
                    self.inFlightLock.withLock {
                        _ = self.inFlight.removeValue(forKey: key)
                    }
                }
                if let thumbnail {
                    // Resposta 200 que não é imagem (página de erro) também conta como falha.
                    if let data = await Self.download(thumbnail, referer: referer, category: category, stopAfterFirstFrame: true),
                       Self.isExpectedThumbnail(data, at: thumbnail) {
                        self.store(data, for: storageKey)
                        return data
                    }
                    guard let data = await Self.download(url, referer: referer, category: category, stopAfterFirstFrame: true),
                          Self.isImage(data) else { return nil }
                    CoverURLOptimizer.recordFailure(host: url.host)
                    self.store(data, for: storageKey)
                    return data
                }
                guard let data = await Self.download(url, referer: referer, category: category, stopAfterFirstFrame: usesThumbnail) else { return nil }
                if let registration {
                    _ = self.chapters.store(data, for: urlString, expected: registration)
                } else {
                    self.store(data, for: storageKey)
                }
                return data
            }
            inFlight[key] = newTask
            return newTask
        }
        return await task.value
    }

    private static func download(
        _ url: URL, referer: String?, category: NetworkCategory, stopAfterFirstFrame: Bool
    ) async -> Data? {
        let req = imageRequest(url, referer: referer)
        if stopAfterFirstFrame { return await streamCover(req) }
        guard let (data, response) = try? await URLSession.shared.data(for: req, delegate: NetworkUsageMeter.shared.delegate(for: category)) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        return data.isEmpty ? nil : data
    }

    static func isMangaDexCover(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "uploads.mangadex.org" && url.path.hasPrefix("/covers/")
    }

    static func imageRequest(_ url: URL, referer: String?) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 20)
        let mangaDexCover = isMangaDexCover(url)
        let mangaDexPage = url.host?.hasSuffix("mangadex.network") == true
        request.setValue(mangaDexCover || mangaDexPage ? "MangaCademy-iOS/1.0" : HTTPClient.browserUserAgent,
                         forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        // Uma capa pública no CDN do MangaDex não pertence ao site que forneceu o catálogo.
        if !mangaDexCover, let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
        return request
    }

    static func isExpectedThumbnail(_ data: Data, at url: URL) -> Bool {
        guard isMangaDexCover(url), url.path.hasSuffix(".256.jpg") else { return isImage(data) }
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int else { return false }
        return (1...256).contains(width)
    }

    /// Capas GIF animadas chegam a dezenas de MB (uma de 59 MB no Monte Tai), mas o app só mostra
    /// o primeiro quadro (`UIImage(data:)` e a impressão digital usam o quadro 0). O download para
    /// assim que ele está completo; os outros formatos vêm inteiros, como antes.
    private static func streamCover(_ req: URLRequest) async -> Data? {
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: req, delegate: NetworkUsageMeter.shared.delegate(for: .cover)) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            bytes.task.cancel()
            return nil
        }
        var buffer: [UInt8] = []
        if response.expectedContentLength > 0 { buffer.reserveCapacity(Int(min(response.expectedContentLength, 8 << 20))) }
        var isGIF: Bool?
        var nextCheck = 64 << 10
        do {
            for try await byte in bytes {
                buffer.append(byte)
                if isGIF == nil, buffer.count == 4 { isGIF = buffer == Array("GIF8".utf8) }
                // Checagens cada vez mais espaçadas: o quadro 0 costuma vir nos primeiros KB.
                if isGIF == true, buffer.count >= nextCheck {
                    nextCheck *= 2
                    if firstFrameComplete(Data(buffer)) {
                        bytes.task.cancel()
                        break
                    }
                }
            }
        } catch {
            return nil
        }
        return buffer.isEmpty ? nil : Data(buffer)
    }

    /// O quadro 0 de um GIF terminou quando o ImageIO já enxerga o começo do quadro seguinte.
    static func firstFrameComplete(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) >= 2 && CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }

    static func isImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }
}

/// Que versão da imagem baixar.
public enum ImageVariant: Sendable {
    /// Exatamente a URL pedida (páginas e imagens soltas).
    case original
    /// Capa para grade e impressão digital: a miniatura do servidor, quando há.
    case coverThumbnail
    /// Capa em tamanho cheio (tela da capa).
    case coverFull
}

/// "Impressão digital" da capa (dHash de 64 bits): a mesma arte redimensionada ou recomprimida
/// por sites diferentes dá hashes quase iguais, o que ajuda a reconhecer a mesma obra
/// mesmo quando os títulos foram traduzidos de formas diferentes.
public enum CoverFingerprint {
    public static func distance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }

    public static func hash(urlString: String?, referer: String?) async -> UInt64? {
        guard let urlString, !looksLikePlaceholder(urlString) else { return nil }
        guard let data = await ImageDiskStore.shared.fetch(urlString: urlString, referer: referer, variant: .coverThumbnail) else { return nil }
        return hash(data: data)
    }

    /// Capas genéricas ("sem imagem") não identificam a obra.
    public static func looksLikePlaceholder(_ urlString: String) -> Bool {
        let lower = urlString.lowercased()
        return ["placeholder", "no-image", "noimage", "no_image", "nocover", "no-cover", "default-cover", "dflazy", "lazy.gif"]
            .contains { lower.contains($0) }
    }

    public static func hash(data: Data) -> UInt64? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        let width = 9, height = 8
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(thumb, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        // Imagem quase lisa (capa em branco, erro do servidor) não tem informação suficiente
        guard let low = pixels.min(), let high = pixels.max(), Int(high) - Int(low) >= 24 else { return nil }

        var value: UInt64 = 0
        var bit: UInt64 = 0
        for y in 0..<height {
            for x in 0..<(width - 1) {
                if pixels[y * width + x] > pixels[y * width + x + 1] {
                    value |= 1 << bit
                }
                bit += 1
            }
        }
        return value
    }
}
