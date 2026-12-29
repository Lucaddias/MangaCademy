import Foundation

/// Uma ocorrência da obra no grafo do inventário: fonte, idioma, endereço e o número do
/// último capítulo que a listagem mostrava (estimativa de quantos capítulos a fonte tem).
public struct GraphRef: Hashable, Sendable {
    public let sourceId: String
    public let remoteUrl: String
    public let language: String
    /// Número do último capítulo na coleta do inventário; `nil` = desconhecido.
    public let chapters: Double?

    public init(sourceId: String, remoteUrl: String, language: String, chapters: Double?) {
        self.sourceId = sourceId
        self.remoteUrl = remoteUrl
        self.language = language
        self.chapters = chapters
    }

    /// Mesmo formato de `WorkSourceRef.id`.
    public var refId: String { "\(sourceId):\(remoteUrl)" }
}

/// Todas as fontes/idiomas conhecidos de uma obra.
public struct GraphWork: Hashable, Sendable {
    /// Linha da obra no grafo: identifica a obra entre fontes ("gw:<id>").
    public let id: Int
    public let refs: [GraphRef]

    public var key: String { "gw:\(id)" }

    /// Idiomas da obra, do que tem mais capítulos para o que tem menos.
    public var languages: [String] {
        var best: [String: Double] = [:]
        for ref in refs { best[ref.language] = max(best[ref.language] ?? -1, ref.chapters ?? 0) }
        return best.keys.sorted { (best[$0]!, $1) > (best[$1]!, $0) }
    }

    /// Referências de um idioma (comparado pela raiz: "pt-BR" = "pt-br"), a com mais
    /// capítulos primeiro; as de contagem desconhecida ficam por último.
    public func ranked(language: String) -> [GraphRef] {
        let base = LanguageCode.base(language)
        return WorkGraph.ranked(refs.filter { LanguageCode.base($0.language) == base })
    }

    /// Maior número de capítulo conhecido no idioma.
    public func estimatedChapters(language: String) -> Double? {
        ranked(language: language).first?.chapters
    }
}

/// Grafo obra → fontes gerado do inventário (`Resources/work_graph.bin`, por
/// `tools/WorkGraph/build_work_graph.py`). Só tem obras presentes em duas fontes ou mais.
///
/// Fica na memória como os bytes do TSV + um índice ordenado de hashes das referências
/// (~13 MB para ~225 mil referências), carregado uma vez fora da thread principal.
public final class WorkGraph: Sendable {
    private let raw: [UInt8]
    private let sourceIds: [String]
    private let lineStart: [Int32]
    private let lineEnd: [Int32]
    /// Hash FNV-1a da referência ("fonte:endereço"), ordenado; `refLine` é paralelo.
    private let refHash: [UInt64]
    private let refLine: [Int32]

    public var count: Int { lineStart.count }

    // MARK: - Carregamento

    /// Grafo do pacote do app, carregado uma vez só e fora da thread principal.
    public static func shared() async -> WorkGraph? {
        await loader.value
    }

    /// Começa a carregar o grafo em segundo plano (sem esperar). Pode ser chamado várias vezes.
    public static func preload() {
        _ = loader
    }

    /// Já carregado (sem esperar); `nil` enquanto carrega ou se o arquivo não existe.
    public static var loaded: WorkGraph? { box.value }

    private static let box = LoadedBox()
    private static let loader = Task.detached(priority: .utility) { () -> WorkGraph? in
        guard let url = Bundle.main.url(forResource: "work_graph", withExtension: "bin"),
              let graph = try? WorkGraph(compressed: Data(contentsOf: url)) else { return nil }
        box.set(graph)
        return graph
    }

    private final class LoadedBox: @unchecked Sendable {
        private let lock = NSLock()
        private var graph: WorkGraph?
        var value: WorkGraph? { lock.lock(); defer { lock.unlock() }; return graph }
        func set(_ graph: WorkGraph) { lock.lock(); self.graph = graph; lock.unlock() }
    }

    public convenience init(compressed: Data) throws {
        let tsv = try (compressed as NSData).decompressed(using: .lzma) as Data
        self.init(tsv: tsv)
    }

    public init(tsv: Data) {
        let raw = [UInt8](tsv)
        let headerEnd = raw.firstIndex(of: 0x0A) ?? raw.count
        sourceIds = raw[0..<headerEnd].split(separator: 0x09, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }

        var lineStart: [Int32] = []
        var lineEnd: [Int32] = []
        var pairs: [(UInt64, Int32)] = []
        pairs.reserveCapacity(raw.count / 40)
        var position = headerEnd + 1
        while position < raw.count {
            let end = raw[position...].firstIndex(of: 0x0A) ?? raw.count
            let line = Int32(lineStart.count)
            lineStart.append(Int32(position))
            lineEnd.append(Int32(end))
            var fieldStart = position
            for index in position...end where index == end || raw[index] == 0x09 {
                if let (sourceIndex, urlRange) = Self.splitRef(raw, fieldStart..<index),
                   sourceIndex < sourceIds.count {
                    pairs.append((Self.hash(sourceIds[sourceIndex], raw[urlRange]), line))
                }
                fieldStart = index + 1
            }
            position = end + 1
        }
        pairs.sort { $0.0 < $1.0 }
        self.raw = raw
        self.lineStart = lineStart
        self.lineEnd = lineEnd
        refHash = pairs.map(\.0)
        refLine = pairs.map(\.1)
    }

    // MARK: - Consulta

    /// Obra que contém a referência ("fonte:endereço"), se o inventário a conhece.
    public func work(forRefId refId: String) -> GraphWork? {
        guard let separator = refId.firstIndex(of: ":") else { return nil }
        let sourceId = String(refId[..<separator])
        let url = Array(refId[refId.index(after: separator)...].utf8)
        return work(sourceId: sourceId, remoteUrl: url)
    }

    public func work(sourceId: String, remoteUrl: String) -> GraphWork? {
        work(sourceId: sourceId, remoteUrl: Array(remoteUrl.utf8))
    }

    /// Obra pela linha (`GraphWork.id`).
    public func work(at id: Int) -> GraphWork? {
        guard lineStart.indices.contains(id) else { return nil }
        return parse(line: id)
    }

    private func work(sourceId: String, remoteUrl url: [UInt8]) -> GraphWork? {
        let target = Self.hash(sourceId, url[...])
        var low = 0, high = refHash.count
        while low < high {
            let mid = (low + high) / 2
            if refHash[mid] < target { low = mid + 1 } else { high = mid }
        }
        // Confere a referência de verdade (colisão de hash é improvável, mas possível).
        while low < refHash.count, refHash[low] == target {
            let work = parse(line: Int(refLine[low]))
            if work.refs.contains(where: { $0.sourceId == sourceId && Array($0.remoteUrl.utf8) == url }) {
                return work
            }
            low += 1
        }
        return nil
    }

    private func parse(line: Int) -> GraphWork {
        let range = Int(lineStart[line])..<Int(lineEnd[line])
        var refs: [GraphRef] = []
        for field in raw[range].split(separator: 0x09) {
            let parts = field.split(separator: 0x7C, maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4,
                  let sourceIndex = Int(String(decoding: parts[0], as: UTF8.self)),
                  sourceIds.indices.contains(sourceIndex) else { continue }
            refs.append(GraphRef(
                sourceId: sourceIds[sourceIndex],
                remoteUrl: String(decoding: parts[3], as: UTF8.self),
                language: String(decoding: parts[1], as: UTF8.self),
                chapters: Double(String(decoding: parts[2], as: UTF8.self))
            ))
        }
        return GraphWork(id: line, refs: refs)
    }

    // MARK: - Utilidades

    /// Mais capítulos primeiro; desconhecidos no fim, na ordem do arquivo.
    static func ranked(_ refs: [GraphRef]) -> [GraphRef] {
        refs.enumerated().sorted { a, b in
            switch (a.element.chapters, b.element.chapters) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    private static func splitRef(_ raw: [UInt8], _ range: Range<Int>) -> (Int, Range<Int>)? {
        var bars: [Int] = []
        for index in range where raw[index] == 0x7C {
            bars.append(index)
            if bars.count == 3 { break }
        }
        guard bars.count == 3, let sourceIndex = Int(String(decoding: raw[range.lowerBound..<bars[0]], as: UTF8.self)) else { return nil }
        return (sourceIndex, (bars[2] + 1)..<range.upperBound)
    }

    private static func hash(_ sourceId: String, _ url: ArraySlice<UInt8>) -> UInt64 {
        var value: UInt64 = 0xcbf29ce484222325
        for byte in sourceId.utf8 { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
        value = (value ^ 0x3A) &* 0x100000001b3
        for byte in url { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
        return value
    }
}
