import Foundation
import Testing
@testable import MihonReader

/// O contexto e os XPath compilados são reaproveitados dentro do documento; nada pode vazar de uma consulta para outra.
struct HTMLDocumentTests {
    private let html = """
    <html><body>
      <div class="card"><a href="/1">Um</a><span>a</span><span>b</span></div>
      <div class="card"><a href="/2">Dois</a><span>c</span></div>
      <div class="card"></div>
      <p>fim</p>
    </body></html>
    """

    private func document() throws -> HTMLDocument {
        try #require(HTMLDocument(html: html, url: URL(string: "https://example.com")))
    }

    @Test func repeatedQueriesOnEachNodeStayRelativeToTheNode() throws {
        let doc = try document()
        for _ in 0..<3 {
            let cards = doc.select("//div[\(cls("card"))]")
            #expect(cards.map { $0.first(".//a")?.text } == ["Um", "Dois", nil])
            #expect(cards.map { $0.select("./span").map(\.text) } == [["a", "b"], ["c"], []])
            // Absoluto depois de relativo volta para o documento inteiro
            #expect(doc.select("//span").count == 3)
            #expect(doc.first("//p")?.text == "fim")
        }
    }

    @Test func firstIsTheFirstInDocumentOrder() throws {
        let doc = try document()
        for xpath in ["//span", "//p | //a", "//span[last()]", "//a/following-sibling::span[1]", "//b"] {
            #expect(doc.first(xpath)?.text == doc.select(xpath).first?.text)
        }
        #expect(doc.first("//p | //a")?.text == "Um")
    }

    @Test func positionalPredicatesDoNotDependOnThePreviousQuery() throws {
        let doc = try document()
        let cards = doc.select("//div")
        #expect(cards[0].first("./span[2]")?.text == "b")
        #expect(cards[1].first("./span[2]") == nil)
        #expect(cards[0].first("./span[last()]")?.text == "b")
        #expect(cards[1].first("./span[position()=1]")?.text == "c")
    }

    @Test func invalidXPathReturnsNothingAndTheDocumentKeepsWorking() throws {
        let doc = try document()
        for bad in ["//div[", "//div[naoExiste(.)]", "//x:div"] {
            #expect(doc.select(bad).isEmpty)
            #expect(doc.select(bad).isEmpty)
            #expect(doc.select("//a").map(\.text) == ["Um", "Dois"])
        }
        // Expressão válida que não devolve nós
        #expect(doc.select("count(//a)").isEmpty)
    }

    @Test func elementsKeepTheDocumentAlive() throws {
        var doc: HTMLDocument? = try document()
        let card = try #require(doc?.first("//div"))
        doc = nil
        #expect(card.first("./a")?.absAttr("href") == "https://example.com/1")
    }

    @Test func concurrentQueriesOnTheSameDocument() throws {
        let doc = try document()
        let lock = NSLock()
        var wrong = 0
        DispatchQueue.concurrentPerform(iterations: 400) { index in
            let ok = index.isMultiple(of: 2)
                ? doc.select("//div").map { $0.select("./span").count } == [2, 1, 0]
                : doc.first("//a[@href='/2']")?.text == "Dois"
            if !ok { lock.withLock { wrong += 1 } }
        }
        #expect(wrong == 0)
    }
}
