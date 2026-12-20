import Foundation
import Testing
@testable import MihonReader

/// O catálogo de fontes vai comprimido no app; sem ele o app cai para as poucas fontes nativas embutidas, sem avisar.
struct BundledResourcesTests {
    @Test func sourceCatalogIsPackedAndComplete() throws {
        #expect(Bundle.main.url(forResource: "sources_catalog.json", withExtension: "lzma") != nil)
        #expect(Bundle.main.url(forResource: "sources_catalog", withExtension: "json") == nil)
        let data = try #require(SourceCatalogLoader.bundledData(in: .main))
        let manifest = try SourceCatalogLoader.load(data: data)
        #expect(manifest.sources.count > 400)
        let loaded = SourceCatalogLoader.loadBundled()
        #expect(loaded.generatedAt == manifest.generatedAt)
        #expect(loaded.sources.count >= manifest.sources.filter { !$0.isNsfw }.count)
        #expect(Set(loaded.sources.map(\.id)).isSuperset(of: SourceCatalogLoader.builtInNativeDefinitions.filter { !$0.isNsfw }.map(\.id)))
    }

    @Test func acceptsTheRawJSONWhenThereIsNoPackedFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("catalogo-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let json = Data(#"{"version":1,"generatedAt":"hoje","sources":[]}"#.utf8)
        try json.write(to: root.appendingPathComponent("sources_catalog.json"))
        let bundle = try #require(Bundle(url: root))
        #expect(SourceCatalogLoader.bundledData(in: bundle) == json)
        #expect(SourceCatalogLoader.loadBundled(bundle: bundle).generatedAt == "hoje")
    }
}
