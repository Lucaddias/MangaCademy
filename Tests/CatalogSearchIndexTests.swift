import Foundation
import Testing
@testable import MihonReader

struct CatalogSearchIndexTests {
    /// Mesmo formato do `search_index.bin` descomprimido, já em ordem de popularidade.
    private let index = CatalogSearchIndex(tsv: Data("""
    54\ten,pt-BR,es\tOne Piece\tWan Pīsu
    31\ten,pt-BR\tSolo Leveling\tNa Honjaman Level Up\u{1F}Only I Level Up
    34\ten,ko\tSolo Leveling: Ragnarok\t
    31\ten\tNaruto\t
    22\ten,pt-BR\tKimetsu no Yaiba\tDemon Slayer\u{1F}Guardiões da Noite
    13\ten\tBerserk\t
    22\ten\tBerserk of Gluttony\t
    6\tja\tONE\t
    3\tpt-BR\tA Mãe do Herói\t
    1\ten\tOnePieceM\t
    1\ten\tSol\t
    """.utf8))

    private func titles(_ query: String, language: String? = nil) -> [String] {
        index.suggestions(for: query, preferredLanguage: language).map(\.title)
    }

    @Test func needsThreeCharacters() {
        #expect(titles("so").isEmpty)
        #expect(titles("s o").isEmpty)
        #expect(titles("  ").isEmpty)
        #expect(!titles("sol").isEmpty)
    }

    @Test func returnsAtMostThreeMostLikelyFirst() {
        let result = titles("sol")
        #expect(result.count == 3)
        // Obra popular que começa com o digitado ganha de um título obscuro idêntico
        #expect(result.first == "Solo Leveling")
    }

    @Test func refinesAsTheUserTypes() {
        #expect(titles("solo l").prefix(2) == ["Solo Leveling", "Solo Leveling: Ragnarok"])
        #expect(titles("solo leveling ra").first == "Solo Leveling: Ragnarok")
        #expect(titles("nar").first == "Naruto")
    }

    @Test func exactTitleWinsOverLongerOnes() {
        #expect(titles("berserk").first == "Berserk")
        #expect(titles("one piece").first == "One Piece")
    }

    @Test func ignoresCaseAccentsAndPunctuation() {
        #expect(titles("A MAE DO").first == "A Mãe do Herói")
        #expect(titles("one-piece!").first == "One Piece")
        #expect(CatalogSearchIndex.normalize("Kimetsu no Yaiba: Édition") == "kimetsu no yaiba edition")
    }

    @Test func matchesAlternativeTitlesAndReportsThem() {
        let result = index.suggestions(for: "demon sla")
        #expect(result.first?.title == "Kimetsu no Yaiba")
        #expect(result.first?.alias == "Demon Slayer")
        #expect(index.suggestions(for: "guardioes").first?.alias == "Guardiões da Noite")
        #expect(index.suggestions(for: "kimetsu").first?.alias == nil)
    }

    @Test func wordsInAnyOrder() {
        #expect(titles("leveling solo").first == "Solo Leveling")
    }

    @Test func toleratesTypos() {
        #expect(titles("berzerk").first == "Berserk")
        #expect(titles("solo levling").first == "Solo Leveling")
        #expect(titles("onepiece").first == "One Piece")
        #expect(titles("narutp").first == "Naruto")
    }

    @Test func nothingWhenNothingIsClose() {
        #expect(titles("xyzqw").isEmpty)
    }

    @Test func carriesLanguagesAndSourceCount() throws {
        let top = try #require(index.suggestions(for: "one piece").first)
        #expect(top.languages == ["en", "pt-BR", "es"])
        #expect(top.sourceCount == 54)
    }

    @Test func bundledIndexLoadsAndFindsPopularWorks() async throws {
        guard let url = Bundle(for: BundleMarker.self).url(forResource: "search_index", withExtension: "bin")
            ?? Bundle.main.url(forResource: "search_index", withExtension: "bin") else { return }
        let bundled = try CatalogSearchIndex(compressed: Data(contentsOf: url))
        #expect(bundled.count > 100_000)
        #expect(bundled.suggestions(for: "one").first?.title == "One Piece")
        #expect(bundled.suggestions(for: "jujutsu").first?.title == "Jujutsu Kaisen")
    }
}

private final class BundleMarker {}
