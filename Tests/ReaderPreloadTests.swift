import Foundation
import Testing
import UIKit
@testable import MihonReader

/// NBR-5: pré-carga do leitor que não gasta bytes com o que ninguém vai ver.
@Suite(.serialized)
struct ReaderPreloadTests {
    // MARK: - Cancelamento

    /// Fechar o leitor (`endSession` → `cancelAll`) corta o download em andamento e as
    /// páginas da fila nem começam. Antes, as 4 páginas iam até o fim (8 MB).
    @Test @MainActor func closingReaderCancelsPendingBytes() async throws {
        // Pedaços lentos (0,1 s × 32 KB ≈ 6,2 s por página): evita que uma pausa de agendamento
        // no CI deixe a primeira página terminar antes de `cancelAll()` ser executado.
        let stub = SlowImageStub.begin(fullSize: 2_000_000, chunkDelay: 0.1)
        defer { stub.end() }
        let pages = (1...4).map { SourcePageItem(pageNumber: $0, imageUrl: stub.url("/data/h/p\($0).jpg")) }

        let prefetcher = ReaderPrefetcher()
        prefetcher.update(pages)
        try await stub.waitUntil { $0.bytesSent > 0 }
        prefetcher.cancelAll()
        try await stub.waitUntil { $0.stopped >= 1 }
        try await Task.sleep(for: .milliseconds(250))

        let state = stub.state
        #expect(state.started.count == 1)
        #expect(state.stopped == 1)
        #expect(state.finished == 0)
        #expect(state.bytesSent < 1_000_000, "enviou \(state.bytesSent) de 8.000.000 bytes")
        #expect(prefetcher.activeURLs.isEmpty)
        for page in pages { #expect(ImageDiskStore.shared.data(for: page.imageUrl) == nil) }
    }

    /// A página na tela que some antes de chegar (rolagem rápida, leitor fechado) desiste do
    /// download. Controle: um pedido que não pode desistir (capa) vai até o fim.
    @Test func cancelledPageLoadStopsDownloadButCoverDoesNot() async throws {
        let stub = SlowImageStub.begin(fullSize: 600_000)
        defer { stub.end() }
        let pageURL = stub.url("/data/h/page.jpg")
        let load = Task { await ImageCache.shared.loadForDisplay(urlString: pageURL, referer: nil, maxPixelWidth: 100, cropBorders: false) }
        try await stub.waitUntilStarted(1)
        load.cancel()
        _ = await load.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(stub.state.stopped == 1)
        #expect(stub.state.bytesSent < 600_000)

        let coverURL = stub.url("/cover.jpg")
        let cover = Task { await ImageDiskStore.shared.fetch(urlString: coverURL, referer: nil) }
        try await stub.waitUntilStarted(2)
        cover.cancel()
        let data = await cover.value
        #expect(data?.count == 600_000)
        #expect(stub.state.finished == 1)
    }

    /// O download só é cancelado quando ninguém mais espera por ele: a pré-carga desiste,
    /// mas a página que a tela está carregando chega inteira, com uma requisição só.
    @Test func downloadSurvivesWhileAnotherScreenWaits() async throws {
        let stub = SlowImageStub.begin(fullSize: 400_000)
        defer { stub.end() }
        let url = stub.url("/data/h/shared.jpg")
        let prefetch = Task { await ImageCache.shared.prefetch(urlString: url, referer: nil) }
        try await stub.waitUntilStarted(1)
        let screen = Task { await ImageDiskStore.shared.fetch(urlString: url, referer: nil, cancellable: true) }
        try await Task.sleep(for: .milliseconds(50))
        prefetch.cancel()
        let data = await screen.value

        #expect(data?.count == 400_000)
        #expect(stub.state.started.count == 1)
        #expect(stub.state.stopped == 0)
    }

    /// Avançar uma página move a janela sem recomeçar o que continua nela.
    @Test @MainActor func slidingWindowKeepsInFlightDownloads() async throws {
        let stub = SlowImageStub.begin(fullSize: 300_000)
        defer { stub.end() }
        let pages = (1...4).map { SourcePageItem(pageNumber: $0, imageUrl: stub.url("/data/h/w\($0).jpg")) }
        let prefetcher = ReaderPrefetcher()
        prefetcher.update(Array(pages[0...2]))
        try await stub.waitUntilStarted(1)
        prefetcher.update(Array(pages[1...3]))
        try await stub.waitUntil { $0.finished >= 3 }

        let state = stub.state
        for page in pages.dropFirst() {
            #expect(state.started[URL(string: page.imageUrl)!.path] == 1)
        }
        #expect(state.stopped == 1)
        prefetcher.cancelAll()
    }

    // MARK: - Política

    @Test func preloadAheadAdapts() {
        #expect(ReaderPreloadPolicy.pagesAhead(setting: 4, onlyOnWifi: false, onWifi: true, dataSaver: false) == 4)
        #expect(ReaderPreloadPolicy.pagesAhead(setting: 4, onlyOnWifi: false, onWifi: false, dataSaver: true) == 2)
        #expect(ReaderPreloadPolicy.pagesAhead(setting: 1, onlyOnWifi: false, onWifi: false, dataSaver: true) == 1)
        #expect(ReaderPreloadPolicy.pagesAhead(setting: 4, onlyOnWifi: true, onWifi: false, dataSaver: false) == 0)
        #expect(ReaderPreloadPolicy.pagesAhead(setting: 0, onlyOnWifi: false, onWifi: true, dataSaver: false) == 0)
    }

    /// O próximo capítulo só é pré-carregado quando falta no máximo uma página.
    @Test func nextChapterWaitsUntilNearEnd() {
        func page(_ chapter: Int, _ n: Int) -> ReaderItem {
            .page(chapterIndex: chapter, page: SourcePageItem(pageNumber: n, imageUrl: "https://x.invalid/\(chapter)/\(n)"), count: 10)
        }
        let items = (1...10).map { page(5, $0) } + [.transition(from: 5, to: 4)] + (1...10).map { page(4, $0) }
        func urls(at index: Int) -> [String] {
            ReaderPreloadPolicy.window(items: items, current: [items[index]], ahead: 4).map(\.imageUrl)
        }
        // Página 3: atual + 4 seguintes do mesmo capítulo.
        #expect(urls(at: 2) == (3...7).map { "https://x.invalid/5/\($0)" })
        // Página 8: só as 2 que faltam; nada do capítulo seguinte ainda.
        #expect(urls(at: 7) == (8...10).map { "https://x.invalid/5/\($0)" })
        // Penúltima: agora entra o começo do próximo.
        #expect(urls(at: 8) == ["https://x.invalid/5/9", "https://x.invalid/5/10", "https://x.invalid/4/1", "https://x.invalid/4/2", "https://x.invalid/4/3"])
        // Na transição: as 4 primeiras do próximo.
        #expect(urls(at: 10) == (1...4).map { "https://x.invalid/4/\($0)" })
        #expect(ReaderPreloadPolicy.window(items: items, current: [items[2]], ahead: 0).isEmpty)
    }

    @Test @MainActor func dataSaverModeFollowsConnection() {
        #expect(DataSaverMode.automatic.isActive(prefersDataSaving: true))
        #expect(!DataSaverMode.automatic.isActive(prefersDataSaving: false))
        #expect(DataSaverMode.on.isActive(prefersDataSaving: false))
        #expect(!DataSaverMode.off.isActive(prefersDataSaving: true))
        let defaults = UserDefaults(suiteName: "reader-ds-\(UUID().uuidString)")!
        #expect(ReaderSettings(defaults: defaults).dataSaver == .on)
    }

    // MARK: - Economia de dados

    /// Com a Economia de dados, as páginas do MangaDex vêm de `/data-saver/` (menores);
    /// sem ela, a qualidade continua a original (`/data/`).
    @Test func dataSaverSwapsMangaDexURLsAndCutsBytes() async throws {
        let stub = SlowImageStub.begin(fullSize: 500_000, saverSize: 120_000, chunkDelay: 0.001)
        defer { stub.end() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlowImageProtocol.self] + (config.protocolClasses ?? [])
        let source = MangaDexSource(http: HTTPClient(configuration: config), api: stub.url(""))

        let pages = try await source.fetchPages(chapterRemoteUrl: "chapter-1", mangaRemoteUrl: "/m")
        #expect(pages.count == 3)
        #expect(pages.allSatisfy { $0.imageUrl.contains("/data/hash1/") })

        var fullBytes = 0
        for page in pages { fullBytes += await ImageDiskStore.shared.fetch(urlString: page.imageUrl, referer: nil)?.count ?? 0 }
        let saverPages = pages.map(\.preferringDataSaver)
        #expect(saverPages.allSatisfy { $0.imageUrl.contains("/data-saver/hash1/") && $0.imageUrl.hasSuffix("-s.jpg") })
        var saverBytes = 0
        for page in saverPages { saverBytes += await ImageDiskStore.shared.fetch(urlString: page.imageUrl, referer: nil)?.count ?? 0 }

        #expect(fullBytes == 1_500_000)
        #expect(saverBytes == 360_000)
        let paths = stub.state.started.keys
        #expect(paths.filter { $0.contains("/data-saver/") }.count == 3)
        #expect(paths.filter { $0.contains("/data/") }.count == 3)
    }

    /// Sem `dataSaver` na resposta (ou com a lista diferente), a página fica como está.
    @Test func missingDataSaverKeepsOriginal() {
        let page = SourcePageItem(pageNumber: 1, imageUrl: "https://a.invalid/data/h/1.jpg")
        #expect(page.preferringDataSaver == page)
        let normalized = SourceResponseNormalizer.normalizePages(
            [SourcePageItem(pageNumber: 1, imageUrl: "https://a.invalid/data/h/1.jpg", dataSaverUrl: "https://a.invalid/data-saver/h/1.jpg")],
            defaultReferer: nil
        )
        #expect(normalized.first?.dataSaverUrl == "https://a.invalid/data-saver/h/1.jpg")
    }

    // MARK: - Variante leve com proteção de resolução

    @Test func pageDataSaverKeepsTheMappingAndRemembersHighResolution() {
        PageDataSaver.reset()
        defer { PageDataSaver.reset() }
        let original = "https://node-a.mangadex.network/data/hash1/1-a.jpg"
        let saver = "https://node-a.mangadex.network/data-saver/hash1/1-a-s.jpg"
        PageDataSaver.register(original: original, saver: saver)
        #expect(PageDataSaver.saver(for: original) == saver)
        #expect(PageDataSaver.original(for: saver) == original)
        #expect(!PageDataSaver.isHighResolution(original))

        PageDataSaver.markHighResolution(original)
        #expect(PageDataSaver.isHighResolution(original))
        PageDataSaver.unregister(original: original)
        #expect(PageDataSaver.saver(for: original) == nil)
        #expect(PageDataSaver.original(for: saver) == nil)
    }

    @Test func pixelWidthReadsMetadataWithoutDecoding() {
        let size = CGSize(width: 1080, height: 1600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }.pngData()!
        #expect(ImageCache.pixelWidth(data) == 1080)
        #expect(ImageCache.pixelWidth(Data([0xAB, 0xCD])) == nil)
    }

    /// Depois que um capítulo é marcado como alta resolução, o leitor não volta a pedir a leve:
    /// evita baixar a variante que seria descartada pelo upgrade.
    @Test @MainActor func highResolutionChapterSkipsTheLightweightVariant() async throws {
        let stub = SlowImageStub.begin(fullSize: 1000, saverSize: 1000, chunkDelay: 0)
        defer {
            stub.end()
            PageDataSaver.reset()
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlowImageProtocol.self] + (config.protocolClasses ?? [])
        let source = MangaDexSource(http: HTTPClient(configuration: config), api: stub.url(""))
        let chapter = SourceChapterItem(
            remoteUrl: "chapter-1", name: "Capítulo 1", chapterNumber: 1, orderIndex: 0,
            sourceId: source.id, mangaRemoteUrl: "/manga/1"
        )
        let first = try await ChapterPageProvider.pages(for: chapter, mangaId: "nbr5-\(stub.token)-a", dataSaver: true, source: source)
        #expect(first.count == 3)
        #expect(first.allSatisfy { $0.imageUrl.contains("/data-saver/") })
        // O stub usa host `.invalid`; o mapeamento real é testado acima com host MangaDex@Home.
        let original = first[0].imageUrl
            .replacingOccurrences(of: "/data-saver/", with: "/data/")
            .replacingOccurrences(of: "-s.jpg", with: ".jpg")
        PageDataSaver.markHighResolution(original)
        let second = try await ChapterPageProvider.pages(for: chapter, mangaId: "nbr5-\(stub.token)-b", dataSaver: true, source: source)
        #expect(second.allSatisfy { $0.imageUrl.contains("/data/") && !$0.imageUrl.contains("/data-saver/") })
    }

    // MARK: - Reaproveitamento sem rede

    /// O MangaDex@Home troca de servidor a cada consulta: a página já guardada no cache do
    /// capítulo é reaproveitada mesmo vinda de outro servidor, sem nenhuma requisição.
    @Test func cachedPageFromAnotherMangaDexServerNeedsNoNetwork() async throws {
        let stub = SlowImageStub.begin(fullSize: 1000)
        defer { stub.end() }
        let token = stub.token
        let first = "https://node-a.mangadex.network/data/\(token)/1.jpg"
        let second = "https://node-b.mangadex.network/data/\(token)/1.jpg"
        #expect(ImageCacheKey.stable(first) == ImageCacheKey.stable(second))
        #expect(ImageCacheKey.stable("https://other.invalid/data/x.jpg") == "https://other.invalid/data/x.jpg")

        let key = "nbr5-\(token)"
        defer { ChapterPageCache.shared.remove(chapter: key) }
        let payload = Data(repeating: 7, count: 2048)
        ChapterPageCache.shared.assign(urls: [first], to: key)
        ChapterPageCache.shared.store(payload, for: first)
        // Reabertura do capítulo: nova lista de páginas, outro servidor.
        ChapterPageCache.shared.assign(urls: [second], to: key)

        let data = await ImageDiskStore.shared.fetch(urlString: second, referer: nil, cancellable: true)
        #expect(data == payload)
        #expect(stub.state.started.isEmpty)
    }
}

// MARK: - Rede falsa

/// Serve imagens em pedaços (como uma conexão lenta) e conta o que saiu, o que parou e o que
/// terminou. Só responde URLs com o `token` do teste, para não colidir com outras suítes.
final class SlowImageStub: @unchecked Sendable {
    struct State {
        var started: [String: Int] = [:]
        var bytesSent = 0
        var stopped = 0
        var finished = 0
    }

    let token = UUID().uuidString.lowercased()
    let fullSize: Int
    let saverSize: Int
    let chunkDelay: Double
    private let lock = NSLock()
    private var _state = State()
    var state: State { lock.withLock { _state } }

    nonisolated(unsafe) static var current: SlowImageStub?

    private init(fullSize: Int, saverSize: Int, chunkDelay: Double) {
        self.fullSize = fullSize
        self.saverSize = saverSize
        self.chunkDelay = chunkDelay
    }

    static func begin(fullSize: Int, saverSize: Int = 1000, chunkDelay: Double = 0.01) -> SlowImageStub {
        let stub = SlowImageStub(fullSize: fullSize, saverSize: saverSize, chunkDelay: chunkDelay)
        current = stub
        ImageSessionStub.install()
        return stub
    }

    func end() {
        Self.current = nil
    }

    func url(_ path: String) -> String { "https://nbr5-\(token).invalid\(path)" }

    func update(_ change: (inout State) -> Void) { lock.withLock { change(&_state) } }

    func waitUntilStarted(_ count: Int) async throws {
        try await waitUntil { $0.started.values.reduce(0, +) >= count }
    }

    func waitUntil(_ condition: (State) -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(state) {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

final class SlowImageProtocol: URLProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private let queue = DispatchQueue(label: "SlowImageProtocol")

    override class func canInit(with request: URLRequest) -> Bool {
        guard let stub = SlowImageStub.current, let url = request.url else { return false }
        return url.host == "nbr5-\(stub.token).invalid" || url.absoluteString.contains(stub.token)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let stub = SlowImageStub.current, let url = request.url else { return }
        stub.update { $0.started[url.path, default: 0] += 1 }
        let body: Data
        if url.path.contains("/at-home/server/") {
            let json: [String: Any] = [
                "result": "ok",
                "baseUrl": stub.url(""),
                "chapter": [
                    "hash": "hash1",
                    "data": ["1-a.jpg", "2-b.jpg", "3-c.jpg"],
                    "dataSaver": ["1-a-s.jpg", "2-b-s.jpg", "3-c-s.jpg"],
                ],
            ]
            body = try! JSONSerialization.data(withJSONObject: json)
        } else {
            body = Data(repeating: 0xAB, count: url.path.contains("/data-saver/") ? stub.saverSize : stub.fullSize)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Cache-Control": "no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        send(body, offset: 0, stub: stub)
    }

    private func send(_ body: Data, offset: Int, stub: SlowImageStub) {
        queue.asyncAfter(deadline: .now() + stub.chunkDelay) { [self] in
            guard !lock.withLock({ stopped }) else { return }
            let end = min(offset + 32 * 1024, body.count)
            if offset < end {
                client?.urlProtocol(self, didLoad: body.subdata(in: offset..<end))
                stub.update { $0.bytesSent += end - offset }
            }
            if end >= body.count {
                lock.withLock { completed = true }
                stub.update { $0.finished += 1 }
                client?.urlProtocolDidFinishLoading(self)
            } else {
                send(body, offset: end, stub: stub)
            }
        }
    }

    override func stopLoading() {
        // `stopLoading` também é chamado depois de terminar; só conta o que foi interrompido.
        let interrupted = lock.withLock { () -> Bool in
            defer { stopped = true }
            return !stopped && !completed
        }
        if interrupted { SlowImageStub.current?.update { $0.stopped += 1 } }
    }

    private var completed = false
}
