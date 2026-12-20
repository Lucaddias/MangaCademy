import Foundation
import Testing
@testable import MihonReader

struct WorkGraphTests {
    private let tsv = """
    asura\tmangadex\tnexus\tky-1
    0|en|352|overgeared\t1|en|1|uuid-og\t2|pt-BR|351|as-aventuras-de-greed\t3|pt-BR||/manga/og|x\t1|th|273|uuid-og
    3|en|10|/a\t0|en|12|/b
    """

    private var graph: WorkGraph { WorkGraph(tsv: Data(tsv.utf8)) }

    @Test func findsWorkByAnyRef() throws {
        let work = try #require(graph.work(forRefId: "mangadex:uuid-og"))
        #expect(work.refs.count == 5)
        #expect(graph.work(forRefId: "nexus:as-aventuras-de-greed")?.id == work.id)
        #expect(graph.work(sourceId: "asura", remoteUrl: "overgeared")?.id == work.id)
        #expect(graph.work(forRefId: "asura:/b")?.id == 1)
        #expect(graph.work(forRefId: "asura:nao-existe") == nil)
        #expect(graph.count == 2)
    }

    @Test func urlMayContainPipe() throws {
        let work = try #require(graph.work(forRefId: "ky-1:/manga/og|x"))
        #expect(work.refs.contains { $0.remoteUrl == "/manga/og|x" && $0.chapters == nil })
    }

    @Test func ranksSourcesByChaptersPerLanguage() throws {
        let work = try #require(graph.work(forRefId: "asura:overgeared"))
        #expect(work.ranked(language: "en").map(\.sourceId) == ["asura", "mangadex"])
        // Mesma raiz de idioma; contagem desconhecida fica por último.
        #expect(work.ranked(language: "pt-br").map(\.sourceId) == ["nexus", "ky-1"])
        #expect(work.estimatedChapters(language: "th") == 273)
        #expect(work.languages == ["en", "pt-BR", "th"])
    }

    @Test func bundledGraphLoads() async throws {
        guard Bundle.main.url(forResource: "work_graph", withExtension: "bin") != nil else { return }
        let graph = try #require(await WorkGraph.shared())
        #expect(graph.count > 1000)
        #expect(WorkGraph.loaded != nil)
    }
}
