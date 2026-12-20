import Foundation
import libxml2

/// Parser HTML tolerante (libxml2 do próprio iOS) com consultas XPath.
/// Substitui o Jsoup nos motores que fazem parsing HTML.
public final class HTMLDocument {
    fileprivate let doc: htmlDocPtr
    public let url: URL?

    /// Contexto e expressões compiladas valem para o documento inteiro: um card repete os mesmos XPath
    /// dezenas de vezes por página, e compilar custa mais que avaliar. Ficam na instância (e não num cache
    /// global) para morrerem com o documento e nunca serem usados por dois documentos ao mesmo tempo.
    private let xpathLock = NSLock()
    private var xpathContext: xmlXPathContextPtr?
    private var compiledXPaths: [String: xmlXPathCompExprPtr] = [:]

    private static let parserInitialized: Bool = {
        xmlInitParser()
        return true
    }()

    public init?(data: Data, url: URL?) {
        _ = Self.parserInitialized
        let options = Int32(
            HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue |
            HTML_PARSE_NONET.rawValue | HTML_PARSE_COMPACT.rawValue
        )
        let parsed: htmlDocPtr? = data.withUnsafeBytes { raw -> htmlDocPtr? in
            guard let base = raw.baseAddress, raw.count > 0 else { return nil }
            return htmlReadMemory(
                base.assumingMemoryBound(to: CChar.self),
                Int32(raw.count),
                url?.absoluteString,
                "UTF-8",
                options
            )
        }
        guard let parsed else { return nil }
        self.doc = parsed
        self.url = url
    }

    public convenience init?(html: String, url: URL?) {
        self.init(data: Data(html.utf8), url: url)
    }

    deinit {
        for expression in compiledXPaths.values { xmlXPathFreeCompExpr(expression) }
        if let xpathContext { xmlXPathFreeContext(xpathContext) }
        xmlFreeDoc(doc)
    }

    /// Executa um XPath absoluto ("//div[...]").
    public func select(_ xpath: String) -> [HTMLElement] {
        evaluate(xpath, node: nil)
    }

    public func first(_ xpath: String) -> HTMLElement? {
        evaluate(xpath, node: nil, limit: 1).first
    }

    /// Conteúdo de todos os <script> concatenado (útil para regex em dados embutidos).
    public var scriptsText: String {
        select("//script").map(\.rawText).joined(separator: "\n")
    }

    /// Expressão já compilada neste documento; `nil` se o XPath for inválido. Chamar com `xpathLock`.
    private func compiled(_ xpath: String) -> xmlXPathCompExprPtr? {
        if let cached = compiledXPaths[xpath] { return cached }
        let expression: xmlXPathCompExprPtr? = xpath.withCString { cstr in
            cstr.withMemoryRebound(to: xmlChar.self, capacity: xpath.utf8.count + 1) { xmlXPathCompile($0) }
        }
        if let expression { compiledXPaths[xpath] = expression }
        return expression
    }

    fileprivate func evaluate(_ xpath: String, node: xmlNodePtr?, limit: Int = .max) -> [HTMLElement] {
        xpathLock.lock()
        defer { xpathLock.unlock() }
        guard let expression = compiled(xpath), let ctx = xpathContext ?? xmlXPathNewContext(doc) else { return [] }
        xpathContext = ctx
        // A avaliação anterior pode ter deixado outro nó/posição no contexto
        ctx.pointee.node = node
        ctx.pointee.contextSize = -1
        ctx.pointee.proximityPosition = -1
        guard let result = xmlXPathCompiledEval(expression, ctx) else {
            // Erro no meio da avaliação: o estado interno não é confiável, o próximo XPath ganha contexto novo
            xmlXPathFreeContext(ctx)
            xpathContext = nil
            return []
        }
        defer { xmlXPathFreeObject(result) }
        guard let set = result.pointee.nodesetval, set.pointee.nodeNr > 0, let tab = set.pointee.nodeTab else { return [] }
        let count = min(Int(set.pointee.nodeNr), limit)
        var out: [HTMLElement] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            if let n = tab[i] {
                out.append(HTMLElement(node: n, document: self))
            }
        }
        return out
    }

    /// Resolve uma URL relativa contra a URL do documento.
    public func absolute(_ raw: String?) -> String? {
        guard var value = raw?.trimmed, !value.isEmpty else { return nil }
        if value.hasPrefix("data:") { return nil }
        if value.hasPrefix("//") { value = "https:" + value }
        if let base = url, let resolved = URL(string: value, relativeTo: base) {
            return resolved.absoluteString
        }
        if let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
           let base = url, let resolved = URL(string: encoded, relativeTo: base) {
            return resolved.absoluteString
        }
        return value
    }
}

public struct HTMLElement {
    fileprivate let node: xmlNodePtr
    /// Mantém o documento vivo enquanto o elemento existir.
    public let document: HTMLDocument

    public var tagName: String {
        guard let name = node.pointee.name else { return "" }
        return String(cString: name)
    }

    public func attr(_ name: String) -> String? {
        guard let value = xmlGetProp(node, name) else { return nil }
        defer { xmlFree(value) }
        return String(cString: value)
    }

    public func hasAttr(_ name: String) -> Bool {
        attr(name) != nil
    }

    /// Atributo resolvido como URL absoluta.
    public func absAttr(_ name: String) -> String? {
        document.absolute(attr(name))
    }

    /// Texto sem normalização (conteúdo de <script>, por exemplo).
    public var rawText: String {
        guard let content = xmlNodeGetContent(node) else { return "" }
        defer { xmlFree(content) }
        return String(cString: content)
    }

    /// Texto com espaços normalizados (equivalente ao `text()` do Jsoup).
    public var text: String {
        rawText.collapsedWhitespace
    }

    /// Apenas os nós de texto filhos diretos (equivalente ao `ownText()` do Jsoup).
    public var ownText: String {
        var parts: [String] = []
        var child = node.pointee.children
        while let c = child {
            if c.pointee.type == XML_TEXT_NODE || c.pointee.type == XML_CDATA_SECTION_NODE,
               let content = xmlNodeGetContent(c) {
                parts.append(String(cString: content))
                xmlFree(content)
            }
            child = c.pointee.next
        }
        return parts.joined(separator: " ").collapsedWhitespace
    }

    /// HTML interno serializado.
    public var innerHTML: String {
        guard let buffer = xmlBufferCreate() else { return "" }
        defer { xmlBufferFree(buffer) }
        var child = node.pointee.children
        while let c = child {
            xmlNodeDump(buffer, document.doc, c, 0, 0)
            child = c.pointee.next
        }
        guard let content = buffer.pointee.content else { return "" }
        return String(cString: content)
    }

    /// XPath relativo a este elemento — use "." no início (".//a", "./div").
    public func select(_ xpath: String) -> [HTMLElement] {
        document.evaluate(xpath, node: node)
    }

    public func first(_ xpath: String) -> HTMLElement? {
        document.evaluate(xpath, node: node, limit: 1).first
    }

    /// URL de imagem considerando os atributos de lazy-load mais comuns.
    public var imageURL: String? {
        for name in ["data-src", "data-lazy-src", "data-lzl-src", "data-cfsrc", "data-manga-src", "data-original"] {
            if let v = attr(name)?.nilIfEmpty, let abs = document.absolute(v) { return abs }
        }
        if let srcset = (attr("data-srcset") ?? attr("srcset"))?.nilIfEmpty, let best = Self.bestFromSrcset(srcset) {
            return document.absolute(best)
        }
        return absAttr("src")
    }

    /// Mantém a URL usada no detalhe e registra a variante menor do `srcset` para a grade.
    public var coverImageURL: String? {
        guard let original = imageURL else { return nil }
        if let srcset = (attr("data-srcset") ?? attr("srcset"))?.nilIfEmpty,
           let pick = Self.coverFromSrcset(srcset, minWidth: CoverURLOptimizer.minSrcsetWidth),
           let thumbnail = document.absolute(pick) {
            CoverURLOptimizer.registerThumbnail(thumbnail, for: original)
        }
        return original
    }

    /// Menor candidato com largura ≥ `minWidth` (ou o maior, se nenhum chega lá).
    /// Só vale para descritores de largura (`350w`); sem eles, nil.
    static func coverFromSrcset(_ srcset: String, minWidth: Int) -> String? {
        let candidates: [(url: String, width: Int)] = srcset.split(separator: ",").compactMap { candidate in
            let parts = candidate.trimmed.split(separator: " ", maxSplits: 1).map(String.init)
            guard let url = parts.first, !url.isEmpty, !url.hasPrefix("data:"), parts.count > 1 else { return nil }
            let descriptor = parts[1].trimmed
            guard descriptor.hasSuffix("w"), let width = Int(descriptor.dropLast()), width > 0 else { return nil }
            return (url, width)
        }
        if let fit = candidates.filter({ $0.width >= minWidth }).min(by: { $0.width < $1.width }) { return fit.url }
        return candidates.max(by: { $0.width < $1.width })?.url
    }

    private static func bestFromSrcset(_ srcset: String) -> String? {
        var best: (String, Double)?
        for candidate in srcset.split(separator: ",") {
            let parts = candidate.trimmed.split(separator: " ", maxSplits: 1).map(String.init)
            guard let url = parts.first, !url.isEmpty else { continue }
            let descriptor = parts.count > 1 ? parts[1].trimmed : "1x"
            let weight = Double(descriptor.dropLast()) ?? 1
            if best == nil || weight > best!.1 { best = (url, weight) }
        }
        return best?.0
    }
}

/// Predicado XPath equivalente ao seletor CSS `.classe`.
@inline(__always)
public func cls(_ name: String) -> String {
    "contains(concat(' ', normalize-space(@class), ' '), ' \(name) ')"
}

extension String {
    var collapsedWhitespace: String {
        split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
