import Foundation

/// Obra sugerida enquanto o usuário digita na busca.
public struct CatalogSuggestion: Identifiable, Hashable, Sendable {
    /// Posição da obra no índice (a ordem do arquivo é a de popularidade).
    public let id: Int
    public let title: String
    /// Título alternativo que casou com a busca, quando não foi o principal.
    public let alias: String?
    public let languages: [String]
    public let sourceCount: Int
}

/// Índice local de todas as obras do inventário (`Resources/search_index.bin`, gerado por
/// `tools/SearchIndex/build_search_index.py`), usado para sugerir títulos a cada letra digitada sem acessar a rede.
///
/// Ordem das sugestões, da mais provável para a menos:
/// 1. título igual ao digitado;
/// 2. título que começa com o digitado;
/// 3. alguma palavra do título começa com o digitado (ou todas as palavras digitadas, em qualquer ordem);
/// 4. o digitado aparece no meio do título;
/// 5. sem nada disso, títulos parecidos (erros de digitação).
/// Dentro de cada nível pesam a popularidade (quantas fontes têm a obra), o idioma preferido
/// e o quanto o título é próximo do tamanho do que foi digitado. Títulos alternativos valem um pouco menos.
public final class CatalogSearchIndex: Sendable {
    public static let minimumQueryLength = 3

    /// TSV descomprimido: `fontes \t idiomas \t título \t alt1 \x1f alt2 ...` por linha.
    private let raw: [UInt8]
    private let lineStart: [Int32]
    private let sourceCounts: [UInt16]
    /// Bit 0: tem português. Bit 1: tem inglês.
    private let languageBits: [UInt8]
    /// Chaves normalizadas (título e alternativos), cada uma precedida de `\n`.
    private let blob: [UInt8]
    private let keyStart: [Int32]
    private let keyEntry: [Int32]
    /// 0 = título principal; n = n-ésimo título alternativo.
    private let keyAlt: [UInt16]

    public var count: Int { lineStart.count }

    // MARK: - Carregamento

    /// Índice do pacote do app, carregado uma vez só e fora da thread principal.
    public static func shared() async -> CatalogSearchIndex? {
        await loader.value
    }

    private static let loader = Task.detached(priority: .utility) { () -> CatalogSearchIndex? in
        guard let url = Bundle.main.url(forResource: "search_index", withExtension: "bin") else { return nil }
        return try? CatalogSearchIndex(compressed: Data(contentsOf: url))
    }

    public convenience init(compressed: Data) throws {
        let tsv = try (compressed as NSData).decompressed(using: .lzma) as Data
        self.init(tsv: tsv)
    }

    public init(tsv: Data) {
        let raw = [UInt8](tsv)
        var lineStart: [Int32] = []
        var sourceCounts: [UInt16] = []
        var languageBits: [UInt8] = []
        var blob: [UInt8] = []
        var keyStart: [Int32] = []
        var keyEntry: [Int32] = []
        var keyAlt: [UInt16] = []
        blob.reserveCapacity(raw.count)

        var position = 0
        while position < raw.count {
            let end = raw[position...].firstIndex(of: 0x0A) ?? raw.count
            let fields = Self.split(raw, position..<end, on: 0x09)
            defer { position = end + 1 }
            guard fields.count >= 3 else { continue }
            let entry = Int32(lineStart.count)
            lineStart.append(Int32(position))
            sourceCounts.append(UInt16(Self.number(raw, fields[0])))
            languageBits.append(Self.languageBits(raw, fields[1]))

            var titles = [fields[2]]
            if fields.count > 3 { titles += Self.split(raw, fields[3], on: 0x1F) }
            for (alt, range) in titles.enumerated() {
                let key = Self.normalizedBytes(raw[range])
                guard !key.isEmpty else { continue }
                blob.append(0x0A)
                keyStart.append(Int32(blob.count))
                keyEntry.append(entry)
                keyAlt.append(UInt16(alt))
                blob.append(contentsOf: key)
            }
        }
        blob.append(0x0A)

        self.raw = raw
        self.lineStart = lineStart
        self.sourceCounts = sourceCounts
        self.languageBits = languageBits
        self.blob = blob
        self.keyStart = keyStart
        self.keyEntry = keyEntry
        self.keyAlt = keyAlt
    }

    // MARK: - Busca

    /// Até `limit` obras para o texto digitado, a mais provável primeiro.
    /// Vazio abaixo de `minimumQueryLength` caracteres (sem contar espaços e pontuação).
    /// - Parameter preferredLanguage: raiz do idioma preferido ("pt", "en") ou `nil` para não favorecer nenhum.
    public func suggestions(for query: String, limit: Int = 3, preferredLanguage: String? = nil) -> [CatalogSuggestion] {
        let normalized = Self.normalize(query)
        guard normalized.filter({ $0 != " " }).count >= Self.minimumQueryLength, limit > 0 else { return [] }
        let needle = Array(normalized.utf8)
        let preferredBit: UInt8 = switch preferredLanguage {
        case "pt": 1
        case "en": 2
        default: 0
        }

        var best: [Int32: Candidate] = [:]
        func consider(key: Int, tier: Double, length: Int) {
            let entry = keyEntry[key]
            let alt = keyAlt[key]
            var score = tier
            score += min(200, 40 * log2(1 + Double(sourceCounts[Int(entry)])))
            if alt > 0 { score -= 30 }
            if preferredBit != 0, languageBits[Int(entry)] & preferredBit != 0 { score += 30 }
            score -= min(80, Double(max(0, length - needle.count)) * 0.8)
            if let current = best[entry], current.score >= score { return }
            best[entry] = Candidate(score: score, alt: alt)
        }

        // 1. O texto inteiro aparece em algum título
        forEachOccurrence(of: needle) { key, offset in
            let length = keyLength(key)
            let start = Int(keyStart[key])
            let endsWord = offset + needle.count == length || blob[start + offset + needle.count] == 0x20
            let tier: Double
            if offset == 0 {
                tier = length == needle.count ? 900 : 820
            } else if blob[start + offset - 1] == 0x20 {
                tier = 700
            } else {
                tier = 450
            }
            consider(key: key, tier: tier + (endsWord ? 25 : 0), length: length)
        }

        // 2. Várias palavras, em qualquer ordem ("leveling solo")
        let tokens = normalized.split(separator: " ").map { Array($0.utf8) }
        if tokens.count > 1 {
            let anchor = tokens.max { $0.count < $1.count }!
            var seen = Set<Int>()
            forEachOccurrence(of: anchor) { key, _ in
                guard seen.insert(key).inserted else { return }
                let words = keyWords(key)
                let allWordPrefixes = tokens.allSatisfy { token in words.contains { $0.starts(with: token) } }
                if allWordPrefixes {
                    consider(key: key, tier: 600, length: keyLength(key))
                } else if tokens.allSatisfy({ keyContains(key, $0) }) {
                    consider(key: key, tier: 420, length: keyLength(key))
                }
            }
        }

        // 3. Poucos resultados: completa com títulos parecidos (erros de digitação)
        if best.count < limit {
            // Espaços no título não contam ("onepiece" = "one piece"): distância 0 vale quase como começo do título
            let maxDistance = needle.count <= 4 ? 1 : needle.count <= 7 ? 2 : 3
            for match in approximateMatches(needle, maxDistance: maxDistance) {
                // Erro que cobre o título inteiro ("berzerk" → "Berserk") vale mais que o começo de um título maior
                let tier = match.distance == 0 ? 780 : 330 - 80 * Double(match.distance) + (match.wholeTitle ? 100 : 0)
                consider(key: match.key, tier: tier, length: keyLength(match.key))
            }
        }

        return best
            .sorted { $0.value.score == $1.value.score ? $0.key < $1.key : $0.value.score > $1.value.score }
            .prefix(limit)
            .map { suggestion(entry: Int($0.key), alt: Int($0.value.alt)) }
    }

    private struct Candidate {
        var score: Double
        var alt: UInt16
    }

    // MARK: - Chaves

    private func keyLength(_ key: Int) -> Int {
        let start = Int(keyStart[key])
        let next = key + 1 < keyStart.count ? Int(keyStart[key + 1]) - 1 : blob.count - 1
        return next - start
    }

    /// Chave cujo trecho contém a posição `offset` do blob.
    private func key(at offset: Int) -> Int {
        var low = 0
        var high = keyStart.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if Int(keyStart[mid]) <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private func forEachOccurrence(of needle: [UInt8], _ body: (_ key: Int, _ offset: Int) -> Void) {
        guard !needle.isEmpty, !keyStart.isEmpty else { return }
        blob.withUnsafeBufferPointer { haystack in
            needle.withUnsafeBufferPointer { pattern in
                guard let base = haystack.baseAddress, let patternBase = pattern.baseAddress else { return }
                var position = 0
                while position < haystack.count,
                      let found = memmem(base + position, haystack.count - position, patternBase, pattern.count) {
                    let offset = UnsafeRawPointer(found) - UnsafeRawPointer(base)
                    let key = self.key(at: offset)
                    body(key, offset - Int(self.keyStart[key]))
                    position = offset + 1
                }
            }
        }
    }

    private func keyWords(_ key: Int) -> [ArraySlice<UInt8>] {
        let start = Int(keyStart[key])
        return blob[start..<(start + keyLength(key))].split(separator: 0x20)
    }

    private func keyContains(_ key: Int, _ token: [UInt8]) -> Bool {
        let start = Int(keyStart[key])
        let length = keyLength(key)
        guard token.count <= length else { return false }
        return blob.withUnsafeBufferPointer { haystack in
            token.withUnsafeBufferPointer { pattern in
                memmem(haystack.baseAddress! + start, length, pattern.baseAddress!, pattern.count) != nil
            }
        }
    }

    /// Espaços do título que podem ser pulados de graça dentro do trecho comparado.
    private static let spaceAllowance = 4

    /// Chaves cujo começo (ou o começo de uma das palavras) fica a até `maxDistance` edições do digitado,
    /// com espaços do título pulados de graça ("onepiece" = "one piece"). Para cedo se a tarefa for cancelada.
    private func approximateMatches(_ needle: [UInt8], maxDistance: Int) -> [(key: Int, distance: Int, wholeTitle: Bool)] {
        let width = needle.count + maxDistance + Self.spaceAllowance + 1
        var previousRow = [Int](repeating: 0, count: width)
        var currentRow = previousRow
        var result: [(key: Int, distance: Int, wholeTitle: Bool)] = []
        blob.withUnsafeBufferPointer { text in
            needle.withUnsafeBufferPointer { pattern in
                previousRow.withUnsafeMutableBufferPointer { first in
                    currentRow.withUnsafeMutableBufferPointer { second in
                        let base = text.baseAddress!
                        let rows = (first.baseAddress!, second.baseAddress!)
                        for key in keyStart.indices {
                            if key & 0x3FFF == 0, Task.isCancelled { return }
                            let start = Int(keyStart[key])
                            let end = start + keyLength(key)
                            var best = maxDistance + 1
                            var wholeTitle = false
                            var word = start
                            while word < end {
                                // Erro de digitação quase nunca está na primeira letra: só compara palavras que
                                // começam como o digitado (ou com as duas primeiras letras trocadas/omitidas)
                                let first = base[word]
                                let second = word + 1 < end ? base[word + 1] : 0
                                if first == pattern[0] || first == pattern[1] || second == pattern[0],
                                   let (distance, coversAll) = Self.prefixDistance(
                                    pattern, text: base + word, available: end - word, max: best - 1, rows: rows
                                ) {
                                    best = distance
                                    wholeTitle = coversAll && word == start
                                    if distance == 0 { break }
                                }
                                while word < end, base[word] != 0x20 { word += 1 }
                                word += 1
                            }
                            if best <= maxDistance { result.append((key, best, wholeTitle)) }
                        }
                    }
                }
            }
        }
        return result
    }

    /// Distância de edição entre `pattern` e o prefixo mais parecido de `text`, e se esse prefixo pode ser o texto
    /// inteiro com a mesma distância; `nil` acima de `max`.
    private static func prefixDistance(
        _ pattern: UnsafeBufferPointer<UInt8>,
        text: UnsafePointer<UInt8>,
        available: Int,
        max maxDistance: Int,
        rows: (UnsafeMutablePointer<Int>, UnsafeMutablePointer<Int>)
    ) -> (distance: Int, coversAll: Bool)? {
        guard maxDistance >= 0 else { return nil }
        let columns = min(available, pattern.count + maxDistance + spaceAllowance)
        guard columns >= pattern.count - maxDistance else { return nil }
        var (previous, current) = rows
        previous[0] = 0
        for j in stride(from: 1, through: columns, by: 1) {
            previous[j] = previous[j - 1] + (text[j - 1] == 0x20 ? 0 : 1)
        }
        for i in 1...pattern.count {
            let char = pattern[i - 1]
            current[0] = i
            var rowMin = i
            for j in stride(from: 1, through: columns, by: 1) {
                let byte = text[j - 1]
                var value = Swift.min(previous[j] + 1, previous[j - 1] + (byte == char ? 0 : 1))
                value = Swift.min(value, current[j - 1] + (byte == 0x20 ? 0 : 1))
                current[j] = value
                if value < rowMin { rowMin = value }
            }
            if rowMin > maxDistance { return nil }
            swap(&previous, &current)
        }
        var distance = Int.max
        for j in 0...columns where previous[j] < distance { distance = previous[j] }
        guard distance <= maxDistance else { return nil }
        return (distance, columns == available && previous[columns] == distance)
    }

    // MARK: - Linhas

    private func suggestion(entry: Int, alt: Int) -> CatalogSuggestion {
        let start = Int(lineStart[entry])
        let end = raw[start...].firstIndex(of: 0x0A) ?? raw.count
        let fields = Self.split(raw, start..<end, on: 0x09)
        let text = { (range: Range<Int>) in String(decoding: self.raw[range], as: UTF8.self) }
        let languages = text(fields[1]).split(separator: ",").map(String.init)
        var alias: String?
        if alt > 0, fields.count > 3 {
            let alts = Self.split(raw, fields[3], on: 0x1F)
            if alt - 1 < alts.count { alias = text(alts[alt - 1]) }
        }
        return CatalogSuggestion(
            id: entry,
            title: text(fields[2]),
            alias: alias,
            languages: languages,
            sourceCount: Int(sourceCounts[entry])
        )
    }

    private static func split(_ bytes: [UInt8], _ range: Range<Int>, on separator: UInt8) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = range.lowerBound
        for index in range where bytes[index] == separator {
            result.append(start..<index)
            start = index + 1
        }
        result.append(start..<range.upperBound)
        return result
    }

    private static func number(_ bytes: [UInt8], _ range: Range<Int>) -> Int {
        var value = 0
        for byte in bytes[range] where (0x30...0x39).contains(byte) {
            value = min(value * 10 + Int(byte - 0x30), Int(UInt16.max))
        }
        return value
    }

    private static func languageBits(_ bytes: [UInt8], _ range: Range<Int>) -> UInt8 {
        var bits: UInt8 = 0
        for code in split(bytes, range, on: 0x2C) {
            guard code.count >= 2 else { continue }
            let base = (bytes[code.lowerBound] | 0x20, bytes[code.lowerBound + 1] | 0x20)
            let isBase = code.count == 2 || bytes[code.lowerBound + 2] == 0x2D
            guard isBase else { continue }
            if base == (0x70, 0x74) { bits |= 1 }
            if base == (0x65, 0x6E) { bits |= 2 }
        }
        return bits
    }

    // MARK: - Normalização

    /// Minúsculas, sem acentos e com pontuação virando espaço: "Kimetsu no Yaiba: Édition" → "kimetsu no yaiba edition".
    public static func normalize(_ text: String) -> String {
        String(decoding: normalizedBytes(ArraySlice(text.utf8)), as: UTF8.self)
    }

    private static func normalizedBytes(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var pendingSpace = false
        func emit(_ byte: UInt8) {
            if pendingSpace, !out.isEmpty { out.append(0x20) }
            pendingSpace = false
            out.append(byte)
        }
        // Caminho rápido para ASCII, que é a maior parte dos títulos
        guard bytes.allSatisfy({ $0 < 0x80 }) else {
            let folded = String(decoding: bytes, as: UTF8.self)
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            for scalar in folded.unicodeScalars {
                if CharacterSet.alphanumerics.contains(scalar) {
                    if pendingSpace, !out.isEmpty { out.append(0x20) }
                    pendingSpace = false
                    out.append(contentsOf: String(scalar).utf8)
                } else {
                    pendingSpace = true
                }
            }
            return out
        }
        for byte in bytes {
            switch byte {
            case 0x30...0x39, 0x61...0x7A: emit(byte)
            case 0x41...0x5A: emit(byte | 0x20)
            default: pendingSpace = true
            }
        }
        return out
    }
}
