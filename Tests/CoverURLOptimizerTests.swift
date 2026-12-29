import Testing
import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import MihonReader

/// Entrega a resposta em pedaços de 16 KB e para quando o cliente cancela, contando o que saiu.
final class ChunkedCoverProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var body = Data()
    static var delivered = 0
    static var holdAfter: Int?
    private let cancelled = DispatchSemaphore(value: 0)
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "nbr1-gif.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (body, holdAfter) = Self.lock.withLock { (Self.body, Self.holdAfter) }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "image/gif", "Content-Length": "\(body.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        DispatchQueue.global().async {
            var offset = 0
            while offset < body.count {
                if Self.lock.withLock({ self.stopped }) { return }
                let chunk = body.subdata(in: offset..<min(offset + 16_384, body.count))
                offset += chunk.count
                Self.lock.withLock { Self.delivered += chunk.count }
                self.client?.urlProtocol(self, didLoad: chunk)
                if offset == holdAfter, self.cancelled.wait(timeout: .now() + 5) == .success { return }
            }
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {
        Self.lock.withLock { stopped = true }
        cancelled.signal()
    }
}

/// GIF animado grande: um quadro desenhado seguido de muitos quadros de ruído (não comprimem).
private func animatedGIF(frames: Int, width: Int, height: Int) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil)!
    let first = coverArt(width: width, height: height).cgImage!
    CGImageDestinationAddImage(dest, first, nil)
    var seed: UInt32 = 1
    for _ in 1..<frames {
        var pixels = (0..<(width * height * 4)).map { _ -> UInt8 in
            seed ^= seed << 13
            seed ^= seed >> 17
            seed ^= seed << 5
            return UInt8(truncatingIfNeeded: seed)
        }
        let ctx = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    }
    CGImageDestinationFinalize(dest)
    return data as Data
}

/// Servidor de capas falso: responde só aos caminhos `/covers/nbr1-…` (únicos deste arquivo),
/// contando requisições e bytes servidos por URL.
final class CoverStubProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var routes: [String: (status: Int, type: String, body: Data)] = [:]
    static var hits: [String: Int] = [:]
    static var bytes = 0

    static func route(_ url: String, status: Int = 200, type: String = "image/jpeg", body: Data) {
        lock.withLock { routes[url] = (status, type, body) }
    }

    static func count(_ url: String) -> Int { lock.withLock { hits[url, default: 0] } }
    static var served: Int { lock.withLock { bytes } }

    static func reset() {
        lock.withLock {
            routes = [:]
            hits = [:]
            bytes = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path.contains("/nbr1-") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!.absoluteString
        let route = Self.lock.withLock { () -> (status: Int, type: String, body: Data) in
            Self.hits[url, default: 0] += 1
            let route = Self.routes[url] ?? (404, "text/html", Data("<html>não encontrado</html>".utf8))
            Self.bytes += route.body.count
            return route
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: route.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": route.type, "Cache-Control": "no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: route.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Desenho com gradiente e formas, para a impressão digital ter o que comparar.
private func coverArt(width: Int, height: Int) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
        let cg = ctx.cgContext
        let colors = [UIColor.systemIndigo.cgColor, UIColor.systemOrange.cgColor] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
        cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        UIColor.white.setFill()
        cg.fillEllipse(in: CGRect(x: width / 5, y: height / 6, width: width / 2, height: width / 2))
        UIColor.black.setFill()
        cg.fill(CGRect(x: width / 2, y: height * 2 / 3, width: width / 3, height: height / 5))
    }
}

private func jpeg(width: Int, height: Int, quality: CGFloat = 0.8) -> Data {
    coverArt(width: width, height: height).jpegData(compressionQuality: quality)!
}

@Suite(.serialized)
struct CoverURLOptimizerTests {
    // MARK: - Reescrita das URLs (padrões conferidos nos servidores reais)

    @Test func mangaDexAndNamiComiAskForThe256Variant() {
        #expect(CoverURLOptimizer.rewrite("https://uploads.namicomi.com/covers/73hLs8EN/cdf1.png")
                == "https://uploads.namicomi.com/covers/73hLs8EN/cdf1.png.256.jpg")
        #expect(CoverURLOptimizer.rewrite("https://uploads.mangadex.org/covers/abc/file.jpg")
                == "https://uploads.mangadex.org/covers/abc/file.jpg.256.jpg")
        // Já é variante (grade do MangaDex, capa grande do detalhe): fica.
        #expect(CoverURLOptimizer.rewrite("https://uploads.mangadex.org/covers/abc/file.jpg.256.jpg") == nil)
        #expect(CoverURLOptimizer.rewrite("https://uploads.mangadex.org/covers/abc/file.jpg.512.jpg") == nil)
    }

    @Test func mangaDexThumbnailRejectsAnUnexpectedFullSizeImage() throws {
        let url = try #require(URL(string: "https://uploads.mangadex.org/covers/abc/file.jpg.256.jpg"))
        #expect(ImageDiskStore.isExpectedThumbnail(jpeg(width: 256, height: 404), at: url))
        #expect(!ImageDiskStore.isExpectedThumbnail(jpeg(width: 600, height: 642), at: url))
    }

    @Test func bloggerShrinksOnlyLargeImages() {
        let base = "https://blogger.googleusercontent.com/img/b/R29vZ2xl/AVvXsEh5t"
        #expect(CoverURLOptimizer.rewrite("\(base)/w600/capa.png") == "\(base)/w360-rj/capa.png")
        #expect(CoverURLOptimizer.rewrite("\(base)/s1600/capa.png") == "\(base)/w360-rj/capa.png")
        #expect(CoverURLOptimizer.rewrite("\(base)/s0/capa.png") == "\(base)/w360-rj/capa.png")
        #expect(CoverURLOptimizer.rewrite("\(base)/w640-h400-p-k-no-nu/capa.png") == "\(base)/w360-rj/capa.png")
        #expect(CoverURLOptimizer.rewrite("\(base)/s320/capa.png") == nil)
        #expect(CoverURLOptimizer.rewrite("https://blogger.googleusercontent.com/img/a/AVvXsEg=s1600")
                == "https://blogger.googleusercontent.com/img/a/AVvXsEg=w360-rj")
        #expect(CoverURLOptimizer.rewrite("https://1.bp.blogspot.com/-x/AAA/s1600/capa.jpg")
                == "https://1.bp.blogspot.com/-x/AAA/w360-rj/capa.jpg")
        // Sem tamanho na URL: não arrisca.
        #expect(CoverURLOptimizer.rewrite("https://blogger.googleusercontent.com/img/b/x/capa.png") == nil)
    }

    @Test func webtoonsAndJetpackAskForLighterVersions() {
        let poster = "https://webtoon-phinf.pstatic.net/20261126_190/1795_JPEG/Poster.jpg"
        #expect(CoverURLOptimizer.rewrite(poster) == poster + "?type=q70")
        #expect(CoverURLOptimizer.rewrite(poster + "?type=q90") == poster + "?type=q70")
        #expect(CoverURLOptimizer.rewrite(poster + "?type=q70") == nil)
        #expect(CoverURLOptimizer.rewrite(poster + "?type=a92") == nil)
        let photon = "https://i0.wp.com/tsundoku.com.br/wp-content/uploads/capa.jpg"
        #expect(CoverURLOptimizer.rewrite(photon) == photon + "?w=360")
        #expect(CoverURLOptimizer.rewrite(photon + "?resize=285,425") == nil)
    }

    @Test func catalogCanDeclareTheThumbnailWhenTheSourceOffersOne() {
        let original = "https://nxthumb.invalid/covers/capa.png"
        let mini = "https://nxthumb.invalid/mini/c360/covers/capa.webp"
        CoverURLOptimizer.registerThumbnail(mini, for: original)
        #expect(CoverURLOptimizer.thumbnail(for: original) == mini)
        #expect(CoverURLOptimizer.thumbnail(for: "https://nxthumb.invalid/covers/outra.png") == nil)
    }

    @Test func asuraUsesCloudflareResizingForCoversOnly() {
        let base = "https://cdn.asurascans.com/asura-images/covers/damn-reincarnation.d3e33a"
        let resized = "https://cdn.asurascans.com/cdn-cgi/image/width=360,quality=75,format=auto,anim=false"
            + "/asura-images/covers/damn-reincarnation.d3e33a"
        #expect(CoverURLOptimizer.rewrite(base + ".webp") == resized + ".webp")
        #expect(CoverURLOptimizer.rewrite(base + ".gif") == resized + ".gif")
        #expect(CoverURLOptimizer.rewrite(resized + ".webp") == nil)
        #expect(CoverURLOptimizer.rewrite(base + ".webp?v=1") == nil)
        #expect(CoverURLOptimizer.rewrite("https://cdn.asurascans.com/asura-images/banners/x.webp") == nil)
        #expect(CoverURLOptimizer.rewrite("https://cdn.asurascans.com/asura-images/pages/nbr1-1.webp") == nil)
    }

    @Test func globalComixAsksForTheMediumCover() {
        let prefix = "https://globalcomix.com/img/processed/comic-cover/49b7002f09e3756bf592b85eaaee3f9e"
        let id = "106802_23662fea7c2ac1dfae307b2e83728e37"
        #expect(CoverURLOptimizer.rewrite("\(prefix)/\(id)_large.webp") == "\(prefix)/\(id)_medium.webp")
        #expect(CoverURLOptimizer.rewrite("\(prefix)/\(id)_medium.webp") == nil)
        #expect(CoverURLOptimizer.rewrite("\(prefix)/\(id)_small.webp") == nil)
        #expect(CoverURLOptimizer.rewrite("https://globalcomix.com/img/processed/banner/x_large.webp") == nil)
    }

    @Test func onlyGIFCoversUseTheByteStream() {
        #expect(ImageDiskStore.shouldStreamCover(URL(string: "https://site.com/capa.gif")!))
        #expect(ImageDiskStore.shouldStreamCover(URL(string: "https://site.com/capa.GIF")!))
        #expect(!ImageDiskStore.shouldStreamCover(URL(string: "https://site.com/capa.png")!))
        #expect(!ImageDiskStore.shouldStreamCover(URL(string: "https://site.com/capa.webp")!))
        #expect(!ImageDiskStore.shouldStreamCover(URL(string:
            "https://cdn.asurascans.com/cdn-cgi/image/width=360,quality=75,format=auto,anim=false/asura-images/covers/nbr1-a.gif")!))
    }

    @Test func unknownServersAndPagesAreLeftAlone() {
        #expect(CoverURLOptimizer.rewrite("https://img.nx-toons.xyz/covers/a.webp") == nil)
        #expect(CoverURLOptimizer.rewrite("https://site.com/wp-content/uploads/capa.jpg") == nil)
        #expect(CoverURLOptimizer.rewrite("file:///tmp/capa.jpg") == nil)
        #expect(CoverURLOptimizer.rewrite("https://uploads.mangadex.org/data/hash/page.png") == nil)
    }

    @Test func srcsetPicksTheSmallestSharpVariant() {
        // Madara: 175/110/350 — antes pegava a maior (350); agora também 350 (menor ≥ 300).
        let madara = "a-175x238.webp 175w, a-110x150.webp 110w, a-350x476.webp 350w"
        #expect(HTMLElement.coverFromSrcset(madara, minWidth: 300) == "a-350x476.webp")
        // WordPress com original no srcset: antes baixava a original (840 px).
        let wordpress = "capa.webp 840w, capa-225x300.webp 225w, capa-768x1024.webp 768w, capa-400x533.webp 400w"
        #expect(HTMLElement.coverFromSrcset(wordpress, minWidth: 300) == "capa-400x533.webp")
        // Nada chega a 300: fica a maior.
        #expect(HTMLElement.coverFromSrcset("p-110x150.jpg 110w, p-175x238.jpg 175w", minWidth: 300) == "p-175x238.jpg")
        // Sem largura (1x/2x): deixa o `imageURL` decidir.
        #expect(HTMLElement.coverFromSrcset("a.jpg 1x, b.jpg 2x", minWidth: 300) == nil)
    }

    @Test func coverImageURLUsesSrcsetWidths() throws {
        let html = """
        <div><img src="https://s.com/wp-content/uploads/capa-225x300.webp" srcset="https://s.com/wp-content/uploads/capa.webp 840w, https://s.com/wp-content/uploads/capa-225x300.webp 225w, https://s.com/wp-content/uploads/capa-768x1024.webp 768w, https://s.com/wp-content/uploads/capa-400x533.webp 400w"></div>
        """
        let doc = try #require(HTMLDocument(html: html, url: URL(string: "https://s.com/")))
        let img = try #require(doc.first("//img"))
        #expect(img.imageURL == "https://s.com/wp-content/uploads/capa.webp")
        let original = try #require(img.coverImageURL)
        #expect(original == img.imageURL)
        #expect(CoverURLOptimizer.thumbnail(for: original) == "https://s.com/wp-content/uploads/capa-400x533.webp")
    }

    // MARK: - Download (economia medida no servidor falso)

    @Test func thumbnailDownloadServesFewerBytesThanOriginal() async {
        let original = "https://uploads.namicomi.com/covers/nbr1-\(UUID().uuidString)/capa.png"
        let thumb = original + ".256.jpg"
        let big = coverArt(width: 1200, height: 1800).pngData()!
        let small = jpeg(width: 256, height: 384)
        CoverStubProtocol.route(original, type: "image/png", body: big)
        CoverStubProtocol.route(thumb, body: small)
        ImageSessionStub.install()
        defer {
            ImageDiskStore.shared.remove(original)
            CoverStubProtocol.reset()
        }

        // Antes: a capa inteira.
        let before = await ImageDiskStore.shared.fetch(urlString: original, referer: nil, variant: .original)
        let bytesBefore = CoverStubProtocol.served
        #expect(before == big)
        ImageDiskStore.shared.remove(original)
        CoverStubProtocol.lock.withLock { CoverStubProtocol.bytes = 0 }

        // Depois: só a miniatura (grade e dHash usam a mesma chave).
        let after = await ImageDiskStore.shared.fetch(urlString: original, referer: nil, variant: .coverThumbnail)
        let bytesAfter = CoverStubProtocol.served
        #expect(after == small)
        #expect(ImageDiskStore.shared.data(for: ImageDiskStore.storageKey(original, variant: .coverThumbnail)) == small)
        #expect(CoverStubProtocol.count(thumb) == 1)
        #expect(bytesAfter * 10 < bytesBefore)
        print("NBR1_COVER_BYTES antes=\(bytesBefore) depois=\(bytesAfter)")

        // Segunda vez (grade depois do dHash): do disco, sem rede.
        _ = await ImageCache.shared.load(urlString: original, referer: nil)
        #expect(CoverStubProtocol.count(thumb) == 1)
        #expect(CoverStubProtocol.count(original) == 1)
    }

    @Test func asuraThumbnailDownloadUsesTheResizedURL() async {
        let original = "https://cdn.asurascans.com/asura-images/covers/nbr1-\(UUID().uuidString).webp"
        let thumb = "https://cdn.asurascans.com/cdn-cgi/image/width=360,quality=75,format=auto,anim=false"
            + "/asura-images/covers/" + (original as NSString).lastPathComponent
        let big = coverArt(width: 900, height: 1350).pngData()!
        let small = jpeg(width: 360, height: 540)
        CoverStubProtocol.route(original, body: big)
        CoverStubProtocol.route(thumb, body: small)
        ImageSessionStub.install()
        defer {
            ImageDiskStore.shared.remove(original)
            CoverStubProtocol.reset()
        }

        let data = await ImageDiskStore.shared.fetch(urlString: original, referer: "https://asurascans.com/", variant: .coverThumbnail)
        #expect(data == small)
        #expect(CoverStubProtocol.count(thumb) == 1)
        #expect(CoverStubProtocol.count(original) == 0)
        print("NBR1_ASURA_COVER_BYTES antes=\(big.count) depois=\(small.count)")
    }

    @Test func missingThumbnailFallsBackToOriginal() async {
        let original = "https://uploads.namicomi.com/covers/nbr1-\(UUID().uuidString)/capa.png"
        let thumb = original + ".256.jpg"
        let big = jpeg(width: 600, height: 900)
        CoverStubProtocol.route(original, body: big)
        CoverStubProtocol.route(thumb, status: 404, type: "text/html", body: Data("<html>404</html>".utf8))
        ImageSessionStub.install()
        defer {
            ImageDiskStore.shared.remove(original)
            CoverStubProtocol.reset()
            CoverURLOptimizer.resetFailures()
        }

        let data = await ImageDiskStore.shared.fetch(urlString: original, referer: nil, variant: .coverThumbnail)
        #expect(data == big)
        #expect(CoverStubProtocol.count(thumb) == 1)
        #expect(CoverStubProtocol.count(original) == 1)
        // A grade reaproveita o fallback guardado no cache da miniatura.
        _ = await ImageDiskStore.shared.fetch(urlString: original, referer: nil, variant: .coverThumbnail)
        #expect(CoverStubProtocol.count(thumb) == 1)
    }

    @Test func thumbnailThatIsNotAnImageFallsBackToOriginal() async {
        let original = "https://blogger.googleusercontent.com/img/b/nbr1-\(UUID().uuidString)/s1600/capa.png"
        let thumb = original.replacingOccurrences(of: "/s1600/", with: "/w360-rj/")
        let big = jpeg(width: 600, height: 900)
        CoverStubProtocol.route(original, body: big)
        CoverStubProtocol.route(thumb, type: "text/html", body: Data("<html>erro</html>".utf8))
        ImageSessionStub.install()
        defer {
            ImageDiskStore.shared.remove(original)
            CoverStubProtocol.reset()
            CoverURLOptimizer.resetFailures()
        }

        let data = await ImageDiskStore.shared.fetch(urlString: original, referer: nil, variant: .coverThumbnail)
        #expect(data == big)
        #expect(CoverStubProtocol.count(thumb) == 1)
    }

    @Test func serverThatRefusesThumbnailsStopsBeingAsked() async {
        let ids = (0..<5).map { _ in "https://uploads.mangadex.org/covers/nbr1-\(UUID().uuidString)/capa.jpg" }
        for url in ids { CoverStubProtocol.route(url, body: jpeg(width: 300, height: 450)) }
        ImageSessionStub.install()
        defer {
            ids.forEach(ImageDiskStore.shared.remove)
            CoverStubProtocol.reset()
            CoverURLOptimizer.resetFailures()
        }

        for url in ids { _ = await ImageDiskStore.shared.fetch(urlString: url, referer: nil, variant: .coverThumbnail) }
        let thumbAttempts = ids.reduce(0) { $0 + CoverStubProtocol.count($1 + ".256.jpg") }
        #expect(thumbAttempts == CoverURLOptimizer.maxFailures)
        #expect(ids.allSatisfy { CoverStubProtocol.count($0) == 1 })
    }

    @Test func fullCoverKeepsTheOriginalUnderItsOwnKey() async {
        let original = "https://uploads.namicomi.com/covers/nbr1-\(UUID().uuidString)/capa.png"
        let thumb = original + ".256.jpg"
        let big = jpeg(width: 900, height: 1350, quality: 0.95)
        let small = jpeg(width: 256, height: 384)
        CoverStubProtocol.route(original, body: big)
        CoverStubProtocol.route(thumb, body: small)
        ImageSessionStub.install()
        defer {
            ImageDiskStore.shared.remove(original)
            CoverStubProtocol.reset()
        }

        let grid = await ImageDiskStore.shared.fetch(urlString: original, referer: nil, variant: .coverThumbnail)
        let full = await ImageDiskStore.shared.fetch(urlString: original, referer: nil, variant: .coverFull)
        #expect(grid == small)
        #expect(full == big)
        // A capa cheia fica na chave original e não sobrescreve a miniatura da grade.
        #expect(ImageDiskStore.shared.data(for: ImageDiskStore.storageKey(original, variant: .coverThumbnail)) == small)
        #expect(ImageDiskStore.shared.data(for: original) == big)
    }

    @Test func pagesNeverGetThumbnails() async {
        // Mesmo numa URL que casaria com a regra, o leitor pede a imagem exata.
        let page = "https://blogger.googleusercontent.com/img/b/nbr1-\(UUID().uuidString)/s1600/pagina.jpg"
        let body = jpeg(width: 800, height: 1200)
        CoverStubProtocol.route(page, body: body)
        ImageSessionStub.install()
        defer {
            ImageDiskStore.shared.remove(page)
            CoverStubProtocol.reset()
        }
        await ImageCache.shared.prefetch(urlString: page, referer: nil)
        #expect(CoverStubProtocol.count(page) == 1)
        #expect(CoverStubProtocol.count(page.replacingOccurrences(of: "/s1600/", with: "/w360-rj/")) == 0)
    }

    @Test func animatedGIFCoverStopsAfterFirstFrame() async throws {
        let gif = animatedGIF(frames: 12, width: 300, height: 450)
        let holdAfter = 512 << 10
        let url = "https://nbr1-gif.invalid/\(UUID().uuidString).gif"
        ChunkedCoverProtocol.lock.withLock {
            ChunkedCoverProtocol.body = gif
            ChunkedCoverProtocol.delivered = 0
            ChunkedCoverProtocol.holdAfter = holdAfter
        }
        ImageSessionStub.install()
        defer {
            ChunkedCoverProtocol.lock.withLock { ChunkedCoverProtocol.holdAfter = nil }
            ImageDiskStore.shared.remove(url)
        }

        let data = try #require(await ImageDiskStore.shared.fetch(urlString: url, referer: nil, variant: .coverThumbnail))
        let delivered = ChunkedCoverProtocol.lock.withLock { ChunkedCoverProtocol.delivered }
        print("NBR1_GIF_BYTES arquivo=\(gif.count) baixado=\(delivered)")
        // Antes vinha o arquivo inteiro; agora só o começo, com o quadro 0 inteiro.
        #expect(delivered * 3 < gif.count)
        #expect(data.count < gif.count)
        #expect(CoverFingerprint.hash(data: data) == CoverFingerprint.hash(data: gif))
        #expect(UIImage(data: data) != nil)

        // A mesma URL, aberta na tela da capa, ainda fornece o arquivo completo.
        ChunkedCoverProtocol.lock.withLock { ChunkedCoverProtocol.holdAfter = nil }
        let full = await ImageDiskStore.shared.fetch(urlString: url, referer: nil, variant: .coverFull)
        #expect(full == gif)
    }

    @Test func nonGIFCoversStillDownloadCompletely() async throws {
        let png = coverArt(width: 900, height: 1350).pngData()!
        let url = "https://nbr1-gif.invalid/\(UUID().uuidString).png"
        ChunkedCoverProtocol.lock.withLock {
            ChunkedCoverProtocol.body = png
            ChunkedCoverProtocol.delivered = 0
        }
        ImageSessionStub.install()
        defer {
            ImageDiskStore.shared.remove(url)
        }
        let data = await ImageDiskStore.shared.fetch(urlString: url, referer: nil, variant: .coverThumbnail)
        #expect(data == png)
    }

    @Test func gifExtensionWithNonGIFPayloadStillDownloadsCompletely() async throws {
        let png = coverArt(width: 300, height: 450).pngData()!
        let url = "https://nbr1-gif.invalid/\(UUID().uuidString).gif"
        ChunkedCoverProtocol.lock.withLock {
            ChunkedCoverProtocol.body = png
            ChunkedCoverProtocol.delivered = 0
            ChunkedCoverProtocol.holdAfter = nil
        }
        ImageSessionStub.install()
        defer {
            ImageDiskStore.shared.remove(url)
            ChunkedCoverProtocol.lock.withLock { ChunkedCoverProtocol.holdAfter = nil }
        }
        let data = await ImageDiskStore.shared.fetch(urlString: url, referer: nil, variant: .coverThumbnail)
        #expect(data == png)
    }

    // MARK: - Impressão digital

    @Test func thumbnailFingerprintStaysCloseToOriginal() throws {
        let original = try #require(CoverFingerprint.hash(data: coverArt(width: 1200, height: 1800).pngData()!))
        let thumb = try #require(CoverFingerprint.hash(data: jpeg(width: 256, height: 384, quality: 0.7)))
        let blogger = try #require(CoverFingerprint.hash(data: jpeg(width: 360, height: 540, quality: 0.75)))
        // A fusão por capa aceita até 4 (sozinha) e 10/14 (com título parecido).
        #expect(CoverFingerprint.distance(original, thumb) <= 2)
        #expect(CoverFingerprint.distance(original, blogger) <= 2)
    }
}
