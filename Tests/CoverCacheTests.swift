import Foundation
import Testing
@testable import MihonReader

struct CoverCacheTests {
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPQSLkDAAIgAWnjEEuPAAAAAElFTkSuQmCC")!
    private static let html = Data("<html><title>Browser verification</title></html>".utf8)

    @Test(arguments: [false, true])
    func mangaDexCoverRecoversFromHTML(hasLegacyEntry: Bool) async throws {
        ImageSessionStub.install()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ImageDiskStore(directory: directory)
        let url = "https://uploads.mangadex.org/covers/\(UUID().uuidString)/test.jpg.256.jpg"
        CoverResponseStub.configure(url: url, responses: [Self.html, Self.png])
        defer {
            CoverResponseStub.remove(url: url)
            try? FileManager.default.removeItem(at: directory)
        }
        if hasLegacyEntry {
            store.store(Self.html, for: url)
            #expect(store.data(for: url) == Self.html)
        }

        let rejected = await store.fetchCover(urlString: url, referer: nil)
        #expect(rejected == nil)
        #expect(store.data(for: url) == nil)

        async let grid = store.fetchCover(urlString: url, referer: nil)
        async let fingerprint = store.fetchCover(urlString: url, referer: nil)
        let (forGrid, forFingerprint) = await (grid, fingerprint)
        #expect(forGrid == Self.png)
        #expect(forFingerprint == Self.png)
        #expect(store.data(for: url) == Self.png)
        #expect(CoverResponseStub.userAgents(for: url) == ["MangaCademy-iOS/1.0", "MangaCademy-iOS/1.0"])
    }
}

final class CoverResponseStub: URLProtocol, @unchecked Sendable {
    private struct Entry {
        var responses: [Data]
        var userAgents: [String] = []
    }

    private static let lock = NSLock()
    private static var entries: [String: Entry] = [:]
    private static let registered = URLProtocol.registerClass(CoverResponseStub.self)

    static func configure(url: String, responses: [Data]) {
        _ = registered
        lock.withLock { entries[url] = Entry(responses: responses) }
    }

    static func remove(url: String) {
        _ = lock.withLock { entries.removeValue(forKey: url) }
    }

    static func userAgents(for url: String) -> [String] {
        lock.withLock { entries[url]?.userAgents ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url?.absoluteString else { return false }
        return lock.withLock { entries[url] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let data: Data? = Self.lock.withLock {
            let key = url.absoluteString
            guard var entry = Self.entries[key], !entry.responses.isEmpty else { return nil }
            entry.userAgents.append(request.value(forHTTPHeaderField: "User-Agent") ?? "")
            let data = entry.responses.removeFirst()
            Self.entries[key] = entry
            return data
        }
        guard let data else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let mimeType = data.first == 0x89 ? "image/png" : "text/html"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": mimeType,
            "Cache-Control": "no-store"
        ])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
