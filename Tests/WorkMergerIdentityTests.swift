import Foundation
import SwiftData
import Testing
@testable import MihonReader

/// Fusão da mesma obra entre fontes quando a guarda de identidade recusa algum grupo,
/// e pela chave do grafo do inventário.
struct WorkMergerIdentityTests {
    private func item(_ source: String, _ url: String, _ title: String, languages: [String] = []) -> SourceMangaItem {
        SourceMangaItem(sourceId: source, remoteUrl: url, title: title, coverUrl: "https://example.invalid/\(source).jpg", languages: languages)
    }

    /// Print do usuário: "Overgeared" em ~10 fontes. A primeira referência tem progresso e a
    /// guarda recusa juntar qualquer coisa ao grupo dela.
    @Test func deniedFirstGroupYieldsAtMostTwoCards() {
        let languages = ["pt-BR", "en", "en", "id", "ar", "ar", "ar", "ar", "es", "fr"]
        let items = languages.enumerated().map { index, language in
            item("fonte-\(index)", "/overgeared", "Overgeared", languages: [language])
        }
        let protected = items[0].id
        var merger = WorkMerger(canMergeIdentities: { identities in
            identities.contains(protected) && identities.count > 1 ? .deny : .allow(preferredID: nil)
        })
        for item in items { merger.add(item, sourceName: item.sourceId) }
        #expect(merger.works.count == 2)
        #expect(merger.works[0].refs.map(\.id) == [protected])
        #expect(merger.works[1].refs.count == 9)
        #expect(Set(merger.works[1].languages) == ["en", "id", "ar", "es", "fr"])
        // Uma capa só por cartão.
        #expect(merger.works[1].coverUrl == items[1].coverUrl)
    }

    @Test func allowedGuardMergesEveryOvergearedIntoOneCard() {
        let items = (0..<10).map { item("fonte-\($0)", "/og", "Overgeared", languages: [$0 == 0 ? "pt-BR" : "en"]) }
        var merger = WorkMerger(canMergeIdentities: { _ in .allow(preferredID: nil) })
        for item in items { merger.add(item, sourceName: item.sourceId) }
        #expect(merger.works.count == 1)
        #expect(merger.works[0].languageBadges(preferred: .all) != nil)
    }

    @Test func graphKeyMergesDifferentTitles() {
        let graph: [String: String] = ["asura:/overgeared": "gw:7", "nexus:/as-aventuras-de-greed": "gw:7"]
        var merger = WorkMerger(canMergeIdentities: { _ in .allow(preferredID: nil) }, graphKey: { graph[$0] })
        merger.add(item("asura", "/overgeared", "Overgeared", languages: ["en"]), sourceName: "Asura")
        merger.add(item("nexus", "/as-aventuras-de-greed", "As Aventuras de Greed", languages: ["pt-BR"]), sourceName: "Nexus")
        #expect(merger.works.count == 1)
        #expect(merger.works[0].refs.count == 2)
        #expect(merger.fuzzyReasons["nexus:/as-aventuras-de-greed"] == "grafo gw:7")
    }

    @Test func graphKeyAloneDoesNotMergeSameSource() {
        let graph: [String: String] = ["asura:/a": "gw:1", "asura:/b": "gw:1"]
        var merger = WorkMerger(canMergeIdentities: { _ in .allow(preferredID: nil) }, graphKey: { graph[$0] })
        merger.add(item("asura", "/a", "Primeira Obra"), sourceName: "Asura")
        merger.add(item("asura", "/b", "Outro Nome Qualquer"), sourceName: "Asura")
        #expect(merger.works.count == 2)
    }

    @Test func graphKeyFindsGroupThatIsNotTheFirst() {
        // A obra encontra pelo grafo o grupo certo mesmo com outros grupos antes dele.
        let graph: [String: String] = ["a:/x": "gw:3", "c:/z": "gw:3"]
        var merger = WorkMerger(canMergeIdentities: { _ in .allow(preferredID: nil) }, graphKey: { graph[$0] })
        merger.add(item("b", "/y", "Sem Relação"), sourceName: "B")
        merger.add(item("a", "/x", "Nome Original"), sourceName: "A")
        merger.add(item("c", "/z", "Nome Traduzido"), sourceName: "C")
        #expect(merger.works.count == 2)
        #expect(merger.works[1].refs.map(\.id) == ["a:/x", "c:/z"])
    }

    @Test func preferredIdentityBecomesTheWorkId() {
        var merger = WorkMerger(canMergeIdentities: { identities in
            .allow(preferredID: identities.contains("b:/og") ? "b:/og" : nil)
        })
        merger.add(item("a", "/og", "Overgeared"), sourceName: "A")
        merger.add(item("b", "/og", "Overgeared"), sourceName: "B")
        merger.add(item("c", "/og", "Overgeared"), sourceName: "C")
        #expect(merger.works.count == 1)
        #expect(merger.works[0].id == "b:/og")
        #expect(merger.works[0].identityRef?.id == "b:/og")
    }
}

/// A guarda real (SwiftData) com o merger: o progresso de uma única identidade continua valendo.
@MainActor
struct WorkMergerLocalStateTests {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }

    init() throws {
        let config = ModelConfiguration(schema: ModelStore.schema, isStoredInMemoryOnly: true)
        container = try ModelContainer(for: ModelStore.schema, configurations: config)
    }

    private func item(_ source: String, title: String = "Overgeared") -> SourceMangaItem {
        SourceMangaItem(sourceId: source, remoteUrl: "/og", title: title, coverUrl: nil, languages: ["en"])
    }

    private func readChapter(mangaId: String, source: String) {
        let chapter = SourceChapterItem(remoteUrl: "/\(source)/1", name: "Cap. 1", chapterNumber: 1, orderIndex: 0,
                                        language: "en", sourceId: source, mangaRemoteUrl: "/og")
        let record = ChapterStore.ensureRecord(for: chapter, mangaId: mangaId, context: context)
        record.isRead = true
        record.lastPageRead = 4
        try? context.save()
    }

    @Test func oneIdentityWithProgressMergesAndKeepsItsId() {
        readChapter(mangaId: "b:/og", source: "b")
        let gate = LocalIdentitySafety.Gate(context: context)
        var merger = WorkMerger(canMergeIdentities: { gate.decide($0) })
        for source in ["a", "b", "c", "d"] { merger.add(item(source), sourceName: source) }
        #expect(merger.works.count == 1)
        let work = merger.works[0]
        #expect(work.id == "b:/og")
        // A tela de detalhes usa `work.id` como id do progresso: os registros lidos continuam lá.
        let progress = ChapterProgress(records: ChapterStore.records(mangaId: work.id, context: context), mangaId: work.id)
        let chapter = SourceChapterItem(remoteUrl: "/b/1", name: "Cap. 1", chapterNumber: 1, orderIndex: 0,
                                        language: "en", sourceId: "b", mangaRemoteUrl: "/og")
        #expect(progress.isRead(chapter))
        #expect(progress.record(chapter)?.lastPageRead == 4)
        #expect(work.identityRef?.id == "b:/og")
    }

    @Test func twoIdentitiesWithProgressYieldTwoCardsNotOnePerSource() {
        readChapter(mangaId: "a:/og", source: "a")
        readChapter(mangaId: "c:/og", source: "c")
        let gate = LocalIdentitySafety.Gate(context: context)
        var merger = WorkMerger(canMergeIdentities: { gate.decide($0) })
        for source in ["a", "b", "c", "d", "e", "f"] { merger.add(item(source), sourceName: source) }
        #expect(merger.works.count == 2)
        #expect(Set(merger.works.map(\.id)) == ["a:/og", "c:/og"])
        #expect(merger.works.map(\.refs.count).reduce(0, +) == 6)
    }
}
