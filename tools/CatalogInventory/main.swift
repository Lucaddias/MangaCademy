import Foundation

// O `TitleConcepts` do app espera esta normalização; ela já existe em `normalizedTitle`.
enum TitleKey {
    static func normalize(_ title: String) -> String { normalizedTitle(title) }
}

/// Vocabulário extra para o inventário: o dicionário do app cobre o básico, aqui
/// entram termos comuns de manhwa/manhua/man ga e palavras de edição/formato que
/// atrapalham (colorido, oficial, webtoon...).
enum TitleLexicon {
    static let extra: [String: String] = {
        let pairs: [(String, String)] = [
            ("regressao", "regression"),
            ("regresion", "regression"),
            ("regresso", "regression"),
            ("retour", "return"),
            ("regressor", "regressor"),
            ("regresor", "regressor"),
            ("regresseur", "regressor"),
            ("retornado", "returner"),
            ("retornada", "returner"),
            ("regresado", "returner"),
            ("regresada", "returner"),
            ("despertar", "awakening"),
            ("eveil", "awakening"),
            ("desperto", "awakened"),
            ("despertado", "awakened"),
            ("guilda", "guild"),
            ("gremio", "guild"),
            ("guilde", "guild"),
            ("porta", "gate"),
            ("portais", "gate"),
            ("puertas", "gate"),
            ("monarca", "monarch"),
            ("monarque", "monarch"),
            ("soberano", "sovereign"),
            ("souverain", "sovereign"),
            ("necromante", "necromancer"),
            ("nigromante", "necromancer"),
            ("necromancien", "necromancer"),
            ("obsessao", "obsession"),
            ("obsesion", "obsession"),
            ("obsession", "obsession"),
            ("transmigracao", "transmigration"),
            ("transmigracion", "transmigration"),
            ("cultivo", "cultivation"),
            ("cultivacion", "cultivation"),
            ("cultivo-marcial", "martial"),
            ("vampiro", "vampire"),
            ("vampiro", "vampire"),
            ("vampire", "vampire"),
            ("lobisomem", "werewolf"),
            ("hombre lobo", "werewolf"),
            ("loup-garou", "werewolf"),
            ("zumbi", "zombie"),
            ("zombi", "zombie"),
            ("apocalipse", "apocalypse"),
            ("apocalipsis", "apocalypse"),
            ("nivelamento", "leveling"),
            ("nivel-up", "leveling"),
            ("subindo", "leveling"),
            ("espada", "sword"),
            ("espadachim", "swordsman"),
            ("mestre-espada", "swordsman"),
            ("demonio", "demon"),
            ("diablo", "devil"),
            ("celestial", "heavenly"),
            ("harem", "harem"),
            ("reverso", "reverse"),
            ("romance", "romance"),
            ("romantico", "romance"),
            ("romantica", "romance"),
            ("contrato", "contract"),
            ("contrat", "contract"),
            ("casamento", "marriage"),
            ("matrimonio", "marriage"),
            ("boda", "marriage"),
            ("mariage", "marriage"),
            ("imperial", "empire"),
            ("imperial-", "empire"),
            ("prisioneiro", "prisoner"),
            ("prisionero", "prisoner"),
            ("prisonnier", "prisoner"),
            ("masmorra", "dungeon"),
            ("mazmorra", "dungeon"),
            ("donjon", "dungeon"),
            ("ranqueamento", "ranking"),
            ("classificacao", "ranking"),
            ("clasificacion", "ranking"),
            ("sombra", "shadow"),
            ("monarca-sombrio", "shadow"),
            ("feiticeira", "witch"),
            ("bruxa", "witch"),
            ("bruja", "witch"),
            ("ceifador", "reaper"),
            ("segador", "reaper"),
            ("faucheur", "reaper"),
            ("santo", "saint"),
            ("santa", "saint"),
            ("saint", "saint"),
            ("pecado", "sin"),
            ("pecados", "sin"),
            ("pecado", "sin"),
            ("anjo", "angel"),
            ("demônio", "demon"),
            ("chefe", "boss"),
            ("boss", "boss"),
            ("jogo", "game"),
            ("jogador", "player"),
            ("jugador", "player"),
            ("torre", "tower"),
            ("tour", "tower"),
            ("caçador", "hunter"),
            ("cazador", "hunter"),
            ("chasseur", "hunter"),
            ("nivel", "level"),
            ("nivel-", "level"),
            ("niveau", "level"),
            ("sistema", "system"),
            ("systeme", "system"),
            ("vida", "life"),
            ("morte", "death"),
            ("muerte", "death"),
            ("sangue", "blood"),
            ("sangre", "blood"),
            ("renascimento", "rebirth"),
            ("renacimiento", "rebirth"),
            ("renascido", "reborn"),
            ("filha", "daughter"),
            ("hija", "daughter"),
            ("filho", "son"),
            ("hijo", "son"),
            ("esposa", "wife"),
            ("marido", "husband"),
            ("amor", "love"),
            ("ilusao", "illusion"),
            ("ilusión", "illusion"),
            ("lua", "moon"),
            ("sol", "sun"),
            ("noite", "night"),
            ("noche", "night"),
            ("coracao", "heart"),
            ("corazon", "heart"),
            ("fim", "end"),
            ("comeco", "beginning"),
            ("inicio", "beginning"),
            ("primeiro", "first"),
            ("primeira", "first"),
            ("primeira-", "first"),
            ("ultimo", "last"),
            ("ultima", "last"),
            ("forte", "strongest"),
            ("mais-forte", "strongest"),
            ("poder", "power"),
            ("segredo", "secret"),
            ("maldicao", "curse"),
            ("amaldicoado", "cursed"),
            ("lenda", "legend"),
            ("lendario", "legendary"),
            ("mestre", "master"),
            ("discipulo", "disciple"),
            ("aluno", "student"),
            ("aluna", "student"),
            ("estudante", "student"),
            ("professor", "teacher"),
            ("professora", "teacher"),
            ("monstro", "monster"),
            ("infinito", "infinite"),
            ("eterno", "eternal"),
            ("destino", "fate"),
            ("escuridao", "darkness"),
            ("luz", "light"),
            ("fogo", "fire"),
            ("gelo", "ice"),
            ("inferno", "hell"),
            ("guerra", "war"),
            ("batalha", "battle"),
            ("assassino", "assassin"),
            ("ladrao", "thief"),
            ("medico", "doctor"),
            ("guia", "guide"),
            ("sobrevivencia", "survival"),
            ("familia", "family"),
            ("gato", "cat"),
            ("cachorro", "dog"),
            ("lobo", "wolf"),
            ("raposa", "fox"),
            ("flor", "flower"),
            ("crianca", "child"),
            ("menino", "boy"),
            ("menina", "girl"),
            ("homem", "man"),
            ("mulher", "woman"),
            ("senhor", "lord"),
            ("senhora", "lady"),
            ("rico", "rich"),
            ("nova", "new"),
            ("novo", "new"),
            ("idade", "age"),
            ("temporada", "season"),
            ("parte", "part"),
            ("apenas", "only"),
            ("genio", "genius"),
            ("lixo", "trash"),
            ("conde", "count"),
            ("desastre", "disaster"),
            ("calamidade", "calamity"),
            ("classe", "class"),
            ("escravo", "slave"),
            ("besta", "beast"),
            ("fantasma", "ghost"),
            ("espirito", "spirit"),
            ("alma", "soul"),
            ("corpo", "body"),
            ("olho", "eye"),
            ("olhos", "eye"),
            ("mao", "hand"),
            ("maos", "hand"),
            ("tempo", "time"),
            ("dia", "day"),
            ("caminho", "path"),
            ("estrada", "road"),
            ("ceu", "sky"),
            ("mar", "sea"),
            ("montanha", "mountain"),
            ("cidade", "city"),
            ("casa", "house"),
            ("palacio", "palace"),
            ("castelo", "castle"),
            ("reino", "kingdom"),
            ("mansao", "villa"),
            ("servo", "servant"),
            ("empregada", "maid"),
            ("mordomo", "butler"),
            ("cozinheiro", "chef"),
            ("idolo", "idol"),
            ("ator", "actor"),
            ("cantor", "singer"),
            ("chefe-", "boss"),
            ("secretaria", "secretary"),
            ("escritorio", "office"),
            ("beijo", "kiss"),
            ("lagrimas", "tears"),
            ("chama", "flame"),
            ("relampago", "lightning"),
            ("tempestade", "storm"),
            ("neve", "snow"),
            ("inverno", "winter"),
            ("verao", "summer"),
            ("primavera", "spring"),
            ("outono", "autumn"),
            ("preto", "black"),
            ("branco", "white"),
            ("vermelho", "red"),
            ("azul", "blue"),
            ("dourado", "golden"),
            ("prata", "silver"),
            ("grande", "great"),
            ("pequeno", "small"),
            ("jovem", "young"),
            ("velho", "old"),
            ("linda", "beautiful"),
            ("lindo", "beautiful"),
            ("feio", "ugly"),
            ("preguicoso", "lazy"),
            ("mal", "evil"),
            ("puro", "pure"),
            ("verdadeiro", "true"),
            ("falso", "fake"),
            ("oculto", "hidden"),
            ("proibido", "forbidden"),
            ("louco", "crazy"),
            ("invencivel", "invincible"),
            ("imortal", "immortal"),
            ("supremo", "supreme"),
            ("absoluto", "absolute"),
            ("marcial", "martial"),
            ("artes", "arts"),
            ("seita", "sect"),
            ("cla", "clan"),
            ("paraiso", "heaven"),
            ("tirano", "tyrant"),
            ("amado", "beloved"),
            ("amante", "lover"),
            ("noivo", "fiance"),
            ("noiva", "bride"),
            ("divorcio", "divorce"),
            ("vinganca", "revenge"),
            ("traicao", "betrayal"),
            ("mercenario", "mercenary"),
            ("soldado", "soldier"),
            ("general", "general"),
            ("comandante", "commander"),
        ]
        var map: [String: String] = [:]
        for (word, concept) in pairs {
            let key = TitleKey.normalize(word)
            if map[key] == nil { map[key] = concept }
        }
        return map
    }()
    /// Palavras de formato/edição/idioma que não dizem nada sobre a história.
    static let stop: Set<String> = [
        "oficial", "official", "colorido", "colorida", "colored", "color", "colour", "full",
        "digital", "webtoon", "webtoons", "manhwa", "manhua", "manga", "mangas", "comic", "comics",
        "quadrinho", "quadrinhos", "historieta", "novel", "novela", "light", "temporada", "season",
        "volume", "vol", "capitulo", "cap", "chapter", "scan", "scans", "scanlator", "traducao",
        "translation", "traduzido", "translated", "ingles", "english", "portugues", "espanol",
        "español", "raw", "raws", "oneshot", "promo", "antologia", "anthology", "completo",
        "completa", "ongoing", "em-andamento", "hiato", "harem-", "genero", "genre",
        "book", "livro", "version", "versao", "edicao", "edition", "edicion", "remaster",
        "remastered", "omnibus", "deluxe", "box", "especial", "special", "extra",
        "bahasa", "indonesia", "indonesian", "japanese", "japones", "coreano", "korean",
        "chines", "chinese", "russian", "russo", "thai", "tailandes", "frances", "french",
        "german", "aleman", "italian", "italiano", "turco", "turkish", "arabic", "arabe",
        "hindi", "filipino", "vietnamita", "vietnamese",
    ]

    /// Chave de comparação de títulos sem as palavras de formato/edição:
    /// "Official Solo Leveling (Volume)" e "Solo Leveling" viram a mesma chave.
    static func mergeKey(_ title: String) -> String? {
        var words = normalizedTitle(title).split(separator: " ").map(String.init)
        words.removeAll { stop.contains($0) }
        guard !words.isEmpty else { return nil }
        let key = words.joined(separator: " ")
        guard !key.allSatisfy({ $0.isNumber || $0 == " " }) else { return nil }
        guard key.count >= 3 || key.unicodeScalars.contains(where: { $0.value > 0x2E80 }) else { return nil }
        return key
    }

    static func tokens(_ title: String) -> Set<String> {
        var out = TitleConcepts.tokens(title)
        out.subtract(stop)
        for raw in TitleKey.normalize(title).split(separator: " ") {
            if let mapped = extra[String(raw)] { out.insert(mapped) }
        }
        out.subtract(stop)
        return out
    }
}

// Inventário do catálogo: percorre as listas (Populares e Recentes) de cada fonte
// do catálogo, salva uma obra por vez em checkpoints por fonte e monta um JSON
// único no fim. É retomável: rodar de novo continua de onde parou e tenta de novo
// as fontes que falharam, até 4 tentativas por fonte.

// MARK: - Modelos salvos

struct WorkRecord: Codable, Sendable {
    var sourceId: String
    var sourceName: String
    var remoteUrl: String
    var title: String
    var altTitles: [String] = []
    var genres: [String] = []
    var latestChapter: String?
    var latestChapterNumber: Double?
    var latestChapterAt: Date?
    var chapterCount: Int?
    var cover: String?
    var languages: [String] = []
    var status: String?
    var isAdult: Bool = false

    var id: String { "\(sourceId):\(remoteUrl)" }
}

struct SourceFile: Codable, Sendable {
    var id: String
    var name: String
    var lang: String
    var tier: String
    var engine: String
    var baseUrl: String
    var status: String = "pending" // pending | ok | failed
    var attempts: Int = 0
    var lastError: String?
    var updatedAt: Date = Date()
    var popularNextPage: Int = 1
    var popularDone: Bool = false
    var latestNextPage: Int = 1
    var latestDone: Bool = false
    var works: [WorkRecord] = []
}

// MARK: - Opções

enum HarvestMode: String, CaseIterable {
    case popular
    case latest
}

struct Options {
    var catalogPath = "Resources/sources_catalog.json"
    var outDir = "tools/CatalogInventory/out"
    var pages = 5
    var maxPages = 200
    var concurrency = 6
    var maxAttempts = 4
    var modes: [HarvestMode] = HarvestMode.allCases
    var onlySources: Set<String> = []
    var cookieFile: String?
    var userAgent: String?
    var assembleOnly = false
    var noAssemble = false
    var verifyMetadata: Int?
    var quiet = false
}

/// Lê cookies no formato Netscape (cookies.txt, exportado do navegador/da WebView)
/// e os entrega ao HTTPCookieStorage usado pelo HTTPClient. É o que permite passar
/// por Cloudflare/login quando o cookie cf_clearance já foi obtido num navegador.
func loadCookies(from path: String) throws -> Int {
    let text = try String(contentsOfFile: path, encoding: .utf8)
    var count = 0
    for raw in text.split(whereSeparator: \.isNewline) {
        var line = String(raw)
        if line.hasPrefix("#HttpOnly_") { line = String(line.dropFirst("#HttpOnly_".count)) }
        else if line.hasPrefix("#") || line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 7 else { continue }
        let domain = parts[0]
        let path = parts[2]
        let secure = parts[3].lowercased() == "true"
        let expires = TimeInterval(parts[4]).map { Date(timeIntervalSince1970: $0) }
        let name = parts[5]
        let value = parts[6]
        var properties: [HTTPCookiePropertyKey: Any] = [
            .domain: domain, .path: path, .name: name, .value: value
        ]
        if secure { properties[.secure] = "TRUE" }
        if let expires, expires > Date() { properties[.expires] = expires }
        guard let cookie = HTTPCookie(properties: properties) else { continue }
        HTTPCookieStorage.shared.setCookie(cookie)
        count += 1
    }
    return count
}

func parseOptions() -> Options {
    var options = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    while !args.isEmpty {
        let arg = args.removeFirst()
        func value() -> String {
            guard !args.isEmpty else {
                FileHandle.standardError.write(Data("falta valor para \(arg)\n".utf8))
                exit(2)
            }
            return args.removeFirst()
        }
        switch arg {
        case "--catalog": options.catalogPath = value()
        case "--out": options.outDir = value()
        case "--pages": options.pages = Int(value()) ?? options.pages
        case "--max-pages": options.maxPages = max(1, Int(value()) ?? options.maxPages)
        case "--concurrency": options.concurrency = max(1, Int(value()) ?? options.concurrency)
        case "--max-attempts": options.maxAttempts = max(1, Int(value()) ?? options.maxAttempts)
        case "--modes":
            let names = value().split(separator: ",").map(String.init)
            options.modes = HarvestMode.allCases.filter { names.contains($0.rawValue) }
        case "--source":
            options.onlySources.formUnion(value().split(separator: ",").map(String.init))
        case "--cookie-file": options.cookieFile = value()
        case "--user-agent": options.userAgent = value()
        case "--assemble-only": options.assembleOnly = true
        case "--no-assemble": options.noAssemble = true
        case "--verify-metadata": options.verifyMetadata = Int(value()) ?? 100
        case "--quiet": options.quiet = true
        case "--help", "-h":
            print("""
            Uso: inventory [opções]
              --catalog <arquivo>    catálogo de fontes (padrão: Resources/sources_catalog.json)
              --out <pasta>          pasta de saída (padrão: tools/CatalogInventory/out)
              --pages <n>            páginas por modo por fonte (padrão: 5; 0 = sem limite)
              --max-pages <n>        teto de páginas quando --pages 0 (padrão: 200)
              --concurrency <n>      fontes em paralelo (padrão: 6)
              --max-attempts <n>     tentativas por fonte (padrão: 4)
              --modes <lista>        popular,latest (padrão: os dois)
              --source <ids>         só estas fontes (teste)
              --cookie-file <arq>    cookies Netscape (cookies.txt) para fontes com Cloudflare/login
              --user-agent <texto>   User-Agent (deve ser o mesmo que obteve os cookies)
              --assemble-only        não busca nada, só monta o JSON final
              --no-assemble          não remonta o JSON final ao terminar
              --verify-metadata <n>  confere autor/descrição dos n primeiros pares sinalizados
              --quiet                sem progresso no terminal
            """)
            exit(0)
        default:
            FileHandle.standardError.write(Data("opção desconhecida: \(arg)\n".utf8))
            exit(2)
        }
    }
    return options
}

// MARK: - Utilidades

let isoFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

func log(_ message: String, quiet: Bool = false) {
    guard !quiet else { return }
    print(message)
    fflush(stdout)
}

func safeFileName(_ id: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
    let scalars = id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
    return String(scalars)
}

func atomicWrite<T: Encodable>(_ value: T, to url: URL, sortedKeys: Bool = false) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = sortedKeys ? [.prettyPrinted, .sortedKeys] : [.prettyPrinted]
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(value)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
}

func decode<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(type, from: Data(contentsOf: url))
}

/// Mesma normalização do `TitleKey` do app: sem acentos, caixa baixa, só alfanuméricos.
func normalizedTitle(_ title: String) -> String {
    var s = title.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
    s = s.replacingOccurrences(of: "&", with: " and ")
    s = s.replacingOccurrences(of: "’", with: "")
    s = s.replacingOccurrences(of: "'", with: "")
    var out = String.UnicodeScalarView()
    for scalar in s.unicodeScalars {
        out.append(CharacterSet.alphanumerics.contains(scalar) ? scalar : " ")
    }
    var words = String(out).split(separator: " ").map(String.init)
    if words.first == "the" && words.count > 1 { words.removeFirst() }
    return words.joined(separator: " ")
}

func titleKey(_ title: String) -> String? {
    let key = normalizedTitle(title)
    guard !key.isEmpty, !key.allSatisfy({ $0.isNumber || $0 == " " }) else { return nil }
    if key.count >= 3 || key.unicodeScalars.contains(where: { $0.value > 0x2E80 }) { return key }
    return nil
}

func chapterNumber(from name: String?) -> Double? {
    guard let name, !name.isEmpty else { return nil }
    guard let regex = try? NSRegularExpression(pattern: "([0-9]+(?:[.,][0-9]+)?)") else { return nil }
    let range = NSRange(name.startIndex..., in: name)
    guard let match = regex.firstMatch(in: name, range: range),
          let matchRange = Range(match.range(at: 1), in: name) else { return nil }
    return Double(name[matchRange].replacingOccurrences(of: ",", with: "."))
}

func uniqueCaseInsensitive(_ values: [String]) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for value in values {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        let key = normalizedTitle(trimmed)
        guard seen.insert(key).inserted else { continue }
        result.append(trimmed)
    }
    return result
}

// MARK: - Coleta

final class Progress {
    private let lock = NSLock()
    private var done = 0
    private let total: Int
    private let quiet: Bool

    init(total: Int, quiet: Bool) {
        self.total = total
        self.quiet = quiet
    }

    func advance(_ text: String) {
        lock.lock()
        done += 1
        let count = done
        lock.unlock()
        log("[\(count)/\(total)] \(text)", quiet: quiet)
    }
}

func sourceFileURL(_ directory: URL, id: String) -> URL {
    directory.appendingPathComponent("sources/\(safeFileName(id)).json")
}

func merge(_ item: SourceMangaItem, into file: inout SourceFile, index: inout [String: Int], sourceLanguage: String) {
    let languages = item.languages.isEmpty
        ? (sourceLanguage == "all" ? [] : [LanguageCode.normalize(sourceLanguage)])
        : item.languages
    let number = chapterNumber(from: item.latestChapterName)
    if let existing = index[item.id] {
        var work = file.works[existing]
        work.altTitles = uniqueCaseInsensitive(work.altTitles + item.altTitles)
        work.genres = uniqueCaseInsensitive(work.genres + item.genres)
        work.languages = uniqueCaseInsensitive(work.languages + languages)
        if work.cover == nil { work.cover = item.coverUrl }
        if work.status == nil { work.status = item.status }
        if let date = item.latestChapterDate,
           work.latestChapterAt == nil || date > (work.latestChapterAt ?? .distantPast) {
            work.latestChapter = item.latestChapterName
            work.latestChapterAt = date
            work.latestChapterNumber = number
        } else if work.latestChapter == nil, let name = item.latestChapterName {
            work.latestChapter = name
            work.latestChapterNumber = number
        }
        work.isAdult = work.isAdult || item.genres.contains(where: ContentFilter.isAdultTag)
        file.works[existing] = work
    } else {
        let work = WorkRecord(
            sourceId: item.sourceId,
            sourceName: file.name,
            remoteUrl: item.remoteUrl,
            title: item.title,
            altTitles: uniqueCaseInsensitive(item.altTitles),
            genres: uniqueCaseInsensitive(item.genres),
            latestChapter: item.latestChapterName,
            latestChapterNumber: number,
            latestChapterAt: item.latestChapterDate,
            cover: item.coverUrl,
            languages: uniqueCaseInsensitive(languages),
            status: item.status,
            isAdult: item.genres.contains(where: ContentFilter.isAdultTag)
        )
        index[item.id] = file.works.count
        file.works.append(work)
    }
}

func modeState(_ mode: HarvestMode, _ file: SourceFile) -> (next: Int, done: Bool) {
    switch mode {
    case .popular: return (file.popularNextPage, file.popularDone)
    case .latest: return (file.latestNextPage, file.latestDone)
    }
}

func setModeState(_ mode: HarvestMode, _ file: inout SourceFile, next: Int, done: Bool) {
    switch mode {
    case .popular: file.popularNextPage = next; file.popularDone = done
    case .latest: file.latestNextPage = next; file.latestDone = done
    }
}

func needsWork(_ file: SourceFile, options: Options) -> Bool {
    for mode in options.modes {
        let state = modeState(mode, file)
        if !state.done && state.next <= effectivePageLimit(options) { return true }
    }
    return false
}

func effectivePageLimit(_ options: Options) -> Int {
    options.pages == 0 ? options.maxPages : options.pages
}

@discardableResult
func harvestSource(
    definition: SourceDefinition,
    router: SourceRouter,
    options: Options,
    directory: URL
) async -> SourceFile? {
    let url = sourceFileURL(directory, id: definition.id)
    var file: SourceFile
    if let loaded = try? decode(SourceFile.self, from: url) {
        file = loaded
    } else {
        file = SourceFile(
            id: definition.id,
            name: definition.name,
            lang: definition.lang,
            tier: definition.tier.rawValue,
            engine: definition.engine.type,
            baseUrl: definition.baseUrl
        )
    }
    guard needsWork(file, options: options) else { return file }
    // O orçamento de tentativas vale para fontes que falharam; uma fonte que está
    // indo bem continua a paginação mesmo depois de muitas páginas.
    guard file.status == "ok" || file.attempts < options.maxAttempts else {
        file.status = "failed"
        try? atomicWrite(file, to: url)
        return file
    }
    guard let source = router.getSource(id: definition.id) else {
        file.status = "failed"
        file.lastError = "fonte não registrada"
        file.attempts += 1
        try? atomicWrite(file, to: url)
        return file
    }

    file.attempts += 1
    var index = Dictionary(uniqueKeysWithValues: file.works.enumerated().map { ($0.element.id, $0.offset) })
    var errorThisAttempt: String?

    for mode in options.modes {
        // Inventário é uma passada só: o disjuntor do roteador esconderia a causa
        // real nas novas tentativas, então cada modo recomeça com a saúde limpa.
        router.resetHealth(for: definition.id)
        var state = modeState(mode, file)
        var emptyStreak = 0
        while !state.done && state.next <= effectivePageLimit(options) {
            do {
                let page: SourceMangaPage
                switch mode {
                case .popular: page = try await source.fetchPopular(page: state.next)
                case .latest: page = try await source.fetchLatest(page: state.next)
                }
                let newItems = page.items.filter { index[$0.id] == nil }.count
                for item in page.items {
                    merge(item, into: &file, index: &index, sourceLanguage: definition.lang)
                }
                // Sites que repetem a última página para sempre não podem prender a coleta.
                emptyStreak = newItems == 0 ? emptyStreak + 1 : 0
                state.next += 1
                state.done = !page.hasNextPage || emptyStreak >= 3
                setModeState(mode, &file, next: state.next, done: state.done)
                // O orçamento de tentativas conta falhas seguidas, não o histórico inteiro.
                file.attempts = 0
                file.updatedAt = Date()
                try atomicWrite(file, to: url)
            } catch {
                errorThisAttempt = "\(mode.rawValue) pág. \(state.next): \(error.localizedDescription)"
                file.lastError = errorThisAttempt
                file.updatedAt = Date()
                try? atomicWrite(file, to: url)
                break
            }
        }
    }

    file.status = errorThisAttempt == nil ? "ok" : "failed"
    if errorThisAttempt == nil { file.lastError = nil }
    file.updatedAt = Date()
    try? atomicWrite(file, to: url)
    return file
}

// MARK: - Montagem final

struct UnifiedSourceRef: Codable {
    var sourceId: String
    var sourceName: String
    var remoteUrl: String
    var title: String
    var language: String?
    var latestChapter: String?
}

struct UnifiedWork: Codable {
    var title: String
    var altTitles: [String]
    var genres: [String]
    var latestChapter: String?
    var latestChapterNumber: Double?
    var latestChapterAt: Date?
    var chapterCount: Int?
    var cover: String?
    var languages: [String]
    var isAdult: Bool
    var sources: [UnifiedSourceRef]
}

struct SourceSummary: Codable {
    var id: String
    var name: String
    var lang: String
    var tier: String
    var engine: String
    var baseUrl: String
    var status: String
    var attempts: Int
    var lastError: String?
    var works: Int
    var updatedAt: Date
}

struct FinalCatalog: Codable {
    var generatedAt: Date
    var settings: [String: String]
    var sources: [SourceSummary]
    var works: [UnifiedWork]
}

// MARK: - Unificação entre idiomas

private struct MergeItem {
    let concepts: Set<String>
    let mainKeys: Set<String>
    let altKeys: Set<String>
    let sourceIds: Set<String>
}

/// Par suspeito que não foi fundido: candidato a conferência entre fontes.
private struct MergeFlag {
    let i: Int
    let j: Int
    let score: Double
    let shared: [String]
}

/// Serialização dos pares que ficaram sem confirmação (para inspeção).
private struct MergeFlagReport: Codable {
    let a: String
    let b: String
    let score: Double
    let shared: [String]
    let latestA: Double?
    let latestB: Double?
    let sourcesA: [String]
    let sourcesB: [String]
    /// "fonte:endereço" de cada lado, para buscar os metadados na fonte certa.
    let refsA: [String]
    let refsB: [String]
}

/// Metadados de uma obra numa fonte, guardados em cache entre execuções.
struct MetadataRecord: Codable {
    var title: String?
    var author: String?
    var artist: String?
    var description: String?
    var altTitles: [String] = []
    var cover: String?
}

private struct DisjointSet {
    var parent: [Int]
    init(_ count: Int) { parent = Array(0..<count) }
    mutating func find(_ value: Int) -> Int {
        var x = value
        while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
        return x
    }
    mutating func union(_ a: Int, _ b: Int) {
        let ra = find(a), rb = find(b)
        if ra != rb { parent[rb] = ra }
    }
}

private func mergeUnified(_ target: inout UnifiedWork, _ other: UnifiedWork) {
    target.altTitles = uniqueCaseInsensitive(target.altTitles + [other.title] + other.altTitles)
    target.altTitles.removeAll { normalizedTitle($0) == normalizedTitle(target.title) }
    target.genres = uniqueCaseInsensitive(target.genres + other.genres)
    target.languages = uniqueCaseInsensitive(target.languages + other.languages)
    target.isAdult = target.isAdult || other.isAdult
    if target.cover == nil { target.cover = other.cover }
    if target.chapterCount == nil { target.chapterCount = other.chapterCount }
    if target.latestChapterAt == nil
        || (other.latestChapterAt ?? .distantPast) > (target.latestChapterAt ?? .distantPast)
        || (other.latestChapterAt == nil && (other.latestChapterNumber ?? 0) > (target.latestChapterNumber ?? 0)) {
        target.latestChapter = other.latestChapter ?? target.latestChapter
        target.latestChapterAt = other.latestChapterAt ?? target.latestChapterAt
        target.latestChapterNumber = other.latestChapterNumber ?? target.latestChapterNumber
    }
    for ref in other.sources where !target.sources.contains(where: { $0.sourceId == ref.sourceId && $0.remoteUrl == ref.remoteUrl }) {
        target.sources.append(ref)
    }
}

/// Junta obras iguais com títulos em idiomas diferentes. Duas pistas:
/// 1. um título principal aparece como título alternativo do outro (ponte de alias, exige 2+ palavras);
/// 2. conceitos dos títulos principais muito parecidos ("A Dama e a Besta" × "The Lady and the Beast").
/// Nunca funde duas obras que dividem a mesma fonte, a não ser que os títulos se confirmem.
func mergeCrossLanguage(_ input: [UnifiedWork]) -> (works: [UnifiedWork], mergedGroups: Int, absorbed: Int) {
    guard input.count > 1 else { return (input, 0, 0) }
    var items: [MergeItem] = []
    items.reserveCapacity(input.count)
    for work in input {
        var mainKeys = Set<String>()
        if let key = TitleLexicon.mergeKey(work.title) { mainKeys.insert(key) }
        var altKeys = Set<String>()
        for title in work.altTitles { if let key = TitleLexicon.mergeKey(title) { altKeys.insert(key) } }
        altKeys.subtract(mainKeys)
        items.append(MergeItem(
            concepts: TitleLexicon.tokens(work.title),
            mainKeys: mainKeys,
            altKeys: altKeys,
            sourceIds: Set(work.sources.map(\.sourceId))
        ))
    }

    var dsu = DisjointSet(input.count)
    var aliasUnions = 0
    var conceptUnions = 0
    var flags: [MergeFlag] = []
    // MERGE_DEBUG=jojo no terminal mostra cada fusão que envolva esse texto.
    let debugNeedle = ProcessInfo.processInfo.environment["MERGE_DEBUG"]?.lowercased()
    func debugUnion(_ a: Int, _ b: Int, _ rule: String, _ evidence: String) {
        guard let needle = debugNeedle else { return }
        guard input[a].title.lowercased().contains(needle) || input[b].title.lowercased().contains(needle) else { return }
        print("MERGE [\(rule) \(evidence)] \(input[a].title) ⇄ \(input[b].title)")
    }

    // 1) Ponte de alias: o título principal de uma é título alternativo da outra.
    var mainOwners: [String: [Int]] = [:]
    var altOwners: [String: [Int]] = [:]
    for (index, item) in items.enumerated() {
        for key in item.mainKeys { mainOwners[key, default: []].append(index) }
        for key in item.altKeys { altOwners[key, default: []].append(index) }
    }
    // "JoJo no Kimyou na Bouken" é prefixo de "JoJo no Kimyou na Bouken Part 4" - são
    // obras diferentes, então um alias que é só o começo do título não conta como ponte.
    func extendsKey(_ key: String, _ item: MergeItem) -> Bool {
        item.mainKeys.contains { $0 != key && $0.hasPrefix(key + " ") }
    }
    // "Parte 1" × "Parte 4": números diferentes no título indicam obras diferentes.
    func numbers(_ item: MergeItem) -> Set<String> {
        Set(item.mainKeys.flatMap { $0.split(separator: " ").filter { $0.allSatisfy(\.isNumber) }.map(String.init) })
    }
    // Títulos principais iguais depois de limpar formato ("Official X (Volume)" × "X").
    // Aqui a mesma fonte pode ter as duas entradas (edição oficial e comum), então não
    // se descarta a fusão só porque sourceIds se repetem.
    for (_, mains) in mainOwners where mains.count > 1 {
        for other in mains.dropFirst() {
            if dsu.find(mains[0]) != dsu.find(other) {
                debugUnion(mains[0], other, "alias", "título principal")
                dsu.union(mains[0], other)
                aliasUnions += 1
            }
        }
    }
    // Alias nos dois lados: "Во всеоружии" é alternativo tanto de Overgeared quanto de
    // "As Aventuras de Greed". Só vale para chaves raras e específicas - "thai" ou
    // "i love you" aparecem em obras sem relação nenhuma.
    for (key, alts) in altOwners where alts.count >= 2 && alts.count <= 50 && key.contains(" ") {
        let tokens = TitleLexicon.tokens(key)
        guard tokens.count >= 2,
              tokens.contains(where: { !TitleConcepts.isCommon($0) && TitleConcepts.isDistinctive($0) }) else { continue }
        for index in 1..<alts.count {
            let a = alts[0], b = alts[index]
            guard a != b, dsu.find(a) != dsu.find(b) else { continue }
            guard items[a].sourceIds.isDisjoint(with: items[b].sourceIds) else { continue }
            let na = numbers(items[a]), nb = numbers(items[b])
            guard na.isEmpty || nb.isEmpty || !na.isDisjoint(with: nb) else { continue }
            if na.isEmpty != nb.isEmpty {
                let umbrella = na.isEmpty ? items[a] : items[b]
                if umbrella.mainKeys.contains(key) { continue }
            }
            guard !extendsKey(key, items[a]), !extendsKey(key, items[b]) else { continue }
            debugUnion(a, b, "alias-alt", key)
            dsu.union(a, b)
            aliasUnions += 1
        }
    }
    for (key, mains) in mainOwners where key.contains(" ") {
        guard let alts = altOwners[key] else { continue }
        for main in mains {
            for alt in alts where main != alt {
                guard items[main].sourceIds.isDisjoint(with: items[alt].sourceIds) else { continue }
                guard !extendsKey(key, items[main]), !extendsKey(key, items[alt]) else { continue }
                let na = numbers(items[main]), nb = numbers(items[alt])
                guard na.isEmpty || nb.isEmpty || !na.isDisjoint(with: nb) else { continue }
                // "JoJo no Kimyou na Bouken" × "JoJo Part 2": o título sem número é a
                // franquia, não a obra numerada; não funde um no outro por alias genérico.
                if na.isEmpty != nb.isEmpty {
                    let umbrella = na.isEmpty ? items[main] : items[alt]
                    if umbrella.mainKeys.contains(key) { continue }
                }
                // Sem conceito em comum o "alias" costuma ser nome de scan/grupo, não da obra.
                guard !items[main].concepts.isDisjoint(with: items[alt].concepts) else { continue }
                if dsu.find(main) != dsu.find(alt) {
                    debugUnion(main, alt, "alias", key)
                    dsu.union(main, alt)
                    aliasUnions += 1
                }
            }
        }
    }

    // 2) Conceitos: no máximo 300 obras por token, para não explodir em palavras comuns.
    var tokenIndex: [String: [Int]] = [:]
    for (index, item) in items.enumerated() {
        for token in item.concepts { tokenIndex[token, default: []].append(index) }
    }
    for i in items.indices {
        var hits: [Int: Int] = [:]
        for token in items[i].concepts {
            guard let list = tokenIndex[token], list.count <= 300 else { continue }
            for j in list where j != i { hits[j, default: 0] += 1 }
        }
        for (j, sharedCount) in hits where j > i && sharedCount >= 2 {
            guard dsu.find(i) != dsu.find(j) else { continue }
            guard items[i].sourceIds.isDisjoint(with: items[j].sourceIds) else { continue }
            let shared = items[i].concepts.intersection(items[j].concepts)
            let score = TitleConcepts.similarity(items[i].concepts, items[j].concepts)
            let distinctiveCount = shared.filter { !TitleConcepts.isCommon($0) && TitleConcepts.isDistinctive($0) }.count
            let distinctive = distinctiveCount > 0
            if (score >= 0.85 && distinctive)
                || (score >= 1 && shared.count >= 2)
                || (score >= 0.8 && shared.count >= 4 && distinctiveCount >= 2) {
                debugUnion(i, j, "conceitos", "\(String(format: "%.2f", score)) \(shared.sorted())")
                dsu.union(i, j)
                conceptUnions += 1
            } else if shared.count >= 3 && score >= 0.5 && flags.count < 100_000 {
                // Parecido, mas sem confirmação: fica para a conferência entre fontes.
                flags.append(MergeFlag(i: i, j: j, score: score, shared: shared.sorted()))
            }
        }
    }

    // 3) Conferência dos sinalizados: só funde com 2+ evidências independentes.
    var verifiedUnions = 0
    for flag in flags.sorted(by: { $0.score > $1.score }) {
        let i = flag.i, j = flag.j
        guard dsu.find(i) != dsu.find(j) else { continue }
        guard items[i].sourceIds.isDisjoint(with: items[j].sourceIds) else { continue }
        var evidence = 0
        let keysA = items[i].mainKeys.union(items[i].altKeys)
        let keysB = items[j].mainKeys.union(items[j].altKeys)
        let exactBridge = keysA.intersection(keysB).contains { key in
            guard key.contains(" ") else { return false }
            let tokens = TitleLexicon.tokens(key)
            return tokens.count >= 2 && tokens.contains { !TitleConcepts.isCommon($0) && TitleConcepts.isDistinctive($0) }
        }
        if exactBridge { evidence += 2 }
        if let la = input[i].latestChapterNumber, let lb = input[j].latestChapterNumber {
            if la == lb { evidence += 1 }
            else if abs(la - lb) > 10 { continue }
        }
        if let ca = input[i].cover, let cb = input[j].cover, ca == cb { evidence += 2 }
        let genresA = Set(input[i].genres.map(normalizedTitle))
        let genresB = Set(input[j].genres.map(normalizedTitle))
        if genresA.count >= 3, genresB.count >= 3 {
            let shared = genresA.intersection(genresB).count
            if shared >= 3, Double(shared) / Double(genresA.union(genresB).count) >= 0.5 { evidence += 1 }
        }
        if evidence >= 2 {
            debugUnion(i, j, "conferência", "evidência \(evidence)")
            dsu.union(i, j)
            verifiedUnions += 1
        }
    }

    if let path = ProcessInfo.processInfo.environment["MERGE_FLAGS"] {
        let report = flags.filter { dsu.find($0.i) != dsu.find($0.j) }.map {
            MergeFlagReport(
                a: input[$0.i].title, b: input[$0.j].title, score: $0.score, shared: $0.shared,
                latestA: input[$0.i].latestChapterNumber, latestB: input[$0.j].latestChapterNumber,
                sourcesA: input[$0.i].sources.map(\.sourceName), sourcesB: input[$0.j].sources.map(\.sourceName),
                refsA: input[$0.i].sources.map { "\($0.sourceId):\($0.remoteUrl)" },
                refsB: input[$0.j].sources.map { "\($0.sourceId):\($0.remoteUrl)" }
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(report) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    var groups: [Int: [Int]] = [:]
    for index in input.indices { groups[dsu.find(index), default: []].append(index) }
    var output: [UnifiedWork] = []
    var mergedGroups = 0
    var absorbed = 0
    for group in groups.values {
        guard group.count > 1 else { output.append(input[group[0]]); continue }
        mergedGroups += 1
        absorbed += group.count - 1
        // Título representativo: o que mais aparece (como principal ou alternativo) no grupo.
        var occurrences: [String: Int] = [:]
        for index in group {
            for title in [input[index].title] + input[index].altTitles {
                if let key = titleKey(title) { occurrences[key, default: 0] += 1 }
            }
        }
        let best = group.max { lhs, rhs in
            let lk = titleKey(input[lhs].title).map { occurrences[$0] ?? 0 } ?? 0
            let rk = titleKey(input[rhs].title).map { occurrences[$0] ?? 0 } ?? 0
            return lk == rk ? input[lhs].title.count > input[rhs].title.count : lk < rk
        } ?? group[0]
        var merged = input[best]
        for index in group where index != best { mergeUnified(&merged, input[index]) }
        output.append(merged)
    }
    output.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    log("  fusões por alias: \(aliasUnions) · por conceitos: \(conceptUnions) · sinalizados: \(flags.count) · confirmados na conferência: \(verifiedUnions)")
    return (output, mergedGroups, absorbed)
}

func assemble(directory: URL, catalogURL: URL, options: Options) throws -> URL {
    let files = (try? FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent("sources"), includingPropertiesForKeys: nil))?
        .filter { $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []

    var sourceFiles: [SourceFile] = []
    for url in files {
        if let file = try? decode(SourceFile.self, from: url) { sourceFiles.append(file) }
    }

    var unified: [String: UnifiedWork] = [:]
    var order: [String] = []
    for file in sourceFiles {
        for work in file.works {
            let key = titleKey(work.title) ?? "\(work.sourceId):\(work.remoteUrl)"
            let ref = UnifiedSourceRef(
                sourceId: work.sourceId,
                sourceName: work.sourceName,
                remoteUrl: work.remoteUrl,
                title: work.title,
                language: work.languages.first,
                latestChapter: work.latestChapter
            )
            if var existing = unified[key] {
                existing.altTitles = uniqueCaseInsensitive(existing.altTitles + work.altTitles)
                existing.genres = uniqueCaseInsensitive(existing.genres + work.genres)
                existing.languages = uniqueCaseInsensitive(existing.languages + work.languages)
                existing.isAdult = existing.isAdult || work.isAdult
                if existing.cover == nil { existing.cover = work.cover }
                if existing.chapterCount == nil { existing.chapterCount = work.chapterCount }
                if existing.latestChapterAt == nil
                    || (work.latestChapterAt ?? .distantPast) > (existing.latestChapterAt ?? .distantPast)
                    || (work.latestChapterAt == nil && (work.latestChapterNumber ?? 0) > (existing.latestChapterNumber ?? 0)) {
                    existing.latestChapter = work.latestChapter ?? existing.latestChapter
                    existing.latestChapterAt = work.latestChapterAt ?? existing.latestChapterAt
                    existing.latestChapterNumber = work.latestChapterNumber ?? existing.latestChapterNumber
                }
                existing.sources.removeAll { $0.sourceId == ref.sourceId && $0.remoteUrl == ref.remoteUrl }
                existing.sources.append(ref)
                unified[key] = existing
            } else {
                unified[key] = UnifiedWork(
                    title: work.title,
                    altTitles: work.altTitles,
                    genres: work.genres,
                    latestChapter: work.latestChapter,
                    latestChapterNumber: work.latestChapterNumber,
                    latestChapterAt: work.latestChapterAt,
                    chapterCount: work.chapterCount,
                    cover: work.cover,
                    languages: work.languages,
                    isAdult: work.isAdult,
                    sources: [ref]
                )
                order.append(key)
            }
        }
    }

    let rawWorks = order.compactMap { unified[$0] }.sorted {
        $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
    }
    let (works, mergedGroups, absorbed) = mergeCrossLanguage(rawWorks)
    log("Unificação entre idiomas: \(mergedGroups) grupos, \(absorbed) obras absorvidas (total \(works.count))", quiet: options.quiet)
    let sources = sourceFiles.map {
        SourceSummary(
            id: $0.id, name: $0.name, lang: $0.lang, tier: $0.tier, engine: $0.engine,
            baseUrl: $0.baseUrl, status: $0.status, attempts: $0.attempts,
            lastError: $0.lastError, works: $0.works.count, updatedAt: $0.updatedAt
        )
    }.sorted {
        if $0.name != $1.name { return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return $0.lang < $1.lang
    }

    let catalog = FinalCatalog(
        generatedAt: Date(),
        settings: ["pages": "\(options.pages)", "modes": options.modes.map(\.rawValue).joined(separator: ",")],
        sources: sources,
        works: works
    )
    let output = directory.appendingPathComponent("catalog_works.json")
    try atomicWrite(catalog, to: output, sortedKeys: true)
    return output
}

// MARK: - Conferência de metadados (autor/descrição)

func metadataTokens(_ text: String?) -> Set<String> {
    guard let text else { return [] }
    var words = normalizedTitle(text).split(separator: " ").map(String.init)
    words.removeAll { $0.count < 3 || TitleLexicon.stop.contains($0) }
    return Set(words)
}

func similarIdentity(_ a: String?, _ b: String?) -> Bool {
    guard let a = a.map(normalizedTitle), let b = b.map(normalizedTitle), !a.isEmpty, !b.isEmpty else { return false }
    return a == b || a.contains(b) || b.contains(a)
}

/// Mesmo autor e mais alguma confirmação (título alternativo, capa, descrição) = mesma obra.
func metadataEvidence(_ a: MetadataRecord, _ b: MetadataRecord) -> String? {
    let authorA = a.author.map(normalizedTitle).flatMap { $0.isEmpty ? nil : $0 }
    let authorB = b.author.map(normalizedTitle).flatMap { $0.isEmpty ? nil : $0 }
    if let x = authorA, let y = authorB, !(x == y || x.contains(y) || y.contains(x)) { return nil }

    var evidence = 0
    var reasons: [String] = []
    if similarIdentity(a.author, b.author) { evidence += 2; reasons.append("autor") }
    if similarIdentity(a.artist, b.artist) { evidence += 1; reasons.append("artista") }
    let keysA = Set(([a.title] + a.altTitles).compactMap { $0 }.compactMap(TitleLexicon.mergeKey))
    let keysB = Set(([b.title] + b.altTitles).compactMap { $0 }.compactMap(TitleLexicon.mergeKey))
    let sharedKey = keysA.intersection(keysB).first { key in
        guard key.contains(" ") else { return false }
        let tokens = TitleLexicon.tokens(key)
        return tokens.count >= 2 && tokens.contains { !TitleConcepts.isCommon($0) && TitleConcepts.isDistinctive($0) }
    }
    if let sharedKey { evidence += 2; reasons.append("título \(sharedKey)") }
    var coverSame = false
    if let ca = a.cover, let cb = b.cover, ca == cb { evidence += 1; coverSame = true; reasons.append("capa") }
    var descriptionScore: Double?
    let da = metadataTokens(a.description), db = metadataTokens(b.description)
    if da.count >= 10, db.count >= 10 {
        let shared = da.intersection(db).count
        let score = Double(shared) / Double(da.union(db).count)
        descriptionScore = score
        if score >= 0.35 { evidence += 1; reasons.append(String(format: "descrição %.2f", score)) }
    }
    let titleA = a.title.map(normalizedTitle) ?? ""
    let titleB = b.title.map(normalizedTitle) ?? ""
    // Mesmo autor com título que é continuação do outro costuma ser spin-off/sequência
    // ("Bungo Stray Dogs" × "Bungo Stray Dogs Wan!"), não a mesma obra.
    if sharedKey == nil, !titleA.isEmpty, !titleB.isEmpty, titleA != titleB,
       titleA.contains(titleB) || titleB.contains(titleA) {
        return nil
    }
    let numsA = Set(titleA.split(separator: " ").filter { $0.allSatisfy(\.isNumber) }.map(String.init))
    let numsB = Set(titleB.split(separator: " ").filter { $0.allSatisfy(\.isNumber) }.map(String.init))
    if !numsA.isEmpty, !numsB.isEmpty, numsA.isDisjoint(with: numsB) { return nil }
    let hasContext = sharedKey != nil || coverSame || (descriptionScore ?? 0) >= 0.35
    return evidence >= 3 && hasContext && !reasons.isEmpty ? reasons.joined(separator: " + ") : nil
}

func verifyFlagMetadata(limit: Int, router: SourceRouter, options: Options, directory: URL) async throws {
    let flagsURL = directory.appendingPathComponent("flags.json")
    let catalogURL = directory.appendingPathComponent("catalog_works.json")
    let cacheURL = directory.appendingPathComponent("metadata_cache.json")
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let flagsData = try? Data(contentsOf: flagsURL),
          let allFlags = try? decoder.decode([MergeFlagReport].self, from: flagsData) else {
        log("Sem flags.json para conferir", quiet: options.quiet)
        return
    }
    var cache: [String: MetadataRecord] = (try? decoder.decode([String: MetadataRecord].self, from: Data(contentsOf: cacheURL))) ?? [:]
    var tried = Set<String>()

    func metadata(for refId: String) async -> MetadataRecord? {
        if let cached = cache[refId] { return cached }
        guard !tried.contains(refId) else { return nil }
        tried.insert(refId)
        guard let separator = refId.firstIndex(of: ":") else { return nil }
        let sourceId = String(refId[..<separator])
        let remoteUrl = String(refId[refId.index(after: separator)...])
        guard let source = router.getSource(id: sourceId),
              let detail = try? await source.fetchMetadata(remoteUrl: remoteUrl) else { return nil }
        let record = MetadataRecord(title: detail.title, author: detail.author, artist: detail.artist,
                                    description: detail.description, altTitles: detail.altTitles, cover: detail.coverUrl)
        cache[refId] = record
        return record
    }

    let flags = Array(allFlags.sorted { $0.score > $1.score }.prefix(limit))
    log("Conferindo metadados de \(flags.count) pares (cache: \(cache.count))", quiet: options.quiet)
    var confirmed: [(MergeFlagReport, String)] = []
    for (number, flag) in flags.enumerated() {
        var left: MetadataRecord?
        for ref in flag.refsA.prefix(6) { if let record = await metadata(for: ref) { left = record; break } }
        var right: MetadataRecord?
        for ref in flag.refsB.prefix(6) { if let record = await metadata(for: ref) { right = record; break } }
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: cacheURL, options: .atomic) }
        guard let left, let right, let reason = metadataEvidence(left, right) else { continue }
        confirmed.append((flag, reason))
        log("  ✓ [\(number + 1)] \(flag.a) × \(flag.b) :: \(reason)", quiet: options.quiet)
    }
    log("Confirmados por metadados: \(confirmed.count) de \(flags.count)", quiet: options.quiet)
    guard !confirmed.isEmpty else { return }

    var catalog = try decoder.decode(FinalCatalog.self, from: Data(contentsOf: catalogURL))
    var refIndex: [String: Int] = [:]
    for (index, work) in catalog.works.enumerated() {
        for ref in work.sources { refIndex["\(ref.sourceId):\(ref.remoteUrl)"] = index }
    }
    var parent = Array(0..<catalog.works.count)
    func find(_ value: Int) -> Int {
        var x = value
        while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
        return x
    }
    func union(_ a: Int, _ b: Int) {
        let ra = find(a), rb = find(b)
        if ra != rb { parent[rb] = ra }
    }
    for (flag, _) in confirmed {
        guard let a = flag.refsA.compactMap({ refIndex[$0] }).first,
              let b = flag.refsB.compactMap({ refIndex[$0] }).first, a != b else { continue }
        union(a, b)
    }
    var groups: [Int: [Int]] = [:]
    for index in catalog.works.indices { groups[find(index), default: []].append(index) }
    var merged: [UnifiedWork] = []
    var mergedGroups = 0
    for group in groups.values {
        guard group.count > 1 else { merged.append(catalog.works[group[0]]); continue }
        mergedGroups += 1
        var work = catalog.works[group[0]]
        for index in group.dropFirst() { mergeUnified(&work, catalog.works[index]) }
        merged.append(work)
    }
    merged.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    catalog.works = merged
    try atomicWrite(catalog, to: catalogURL, sortedKeys: true)
    log("Metadados fundiram \(mergedGroups) grupos; total \(merged.count) obras", quiet: options.quiet)
}

// MARK: - Principal

let options = parseOptions()
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let catalogURL = URL(fileURLWithPath: options.catalogPath).path.hasPrefix("/")
    ? URL(fileURLWithPath: options.catalogPath)
    : root.appendingPathComponent(options.catalogPath)
let directory = URL(fileURLWithPath: options.outDir).path.hasPrefix("/")
    ? URL(fileURLWithPath: options.outDir)
    : root.appendingPathComponent(options.outDir)

let manifest = try SourceCatalogLoader.load(data: Data(contentsOf: catalogURL))
let router = SourceRouter(definitions: manifest.sources, defaults: UserDefaults(suiteName: "catalog-inventory")!)

if let userAgent = options.userAgent {
    HTTPClient.userAgentOverride = userAgent
}
if let cookieFile = options.cookieFile {
    let count = try loadCookies(from: cookieFile)
    log("Cookies carregados: \(count)", quiet: options.quiet)
}

if !options.assembleOnly {
    var definitions = router.definitions
    if !options.onlySources.isEmpty {
        definitions = definitions.filter { options.onlySources.contains($0.id) }
    }
    let progress = Progress(total: definitions.count, quiet: options.quiet)
    log("Fontes: \(definitions.count) · páginas por modo: \(effectivePageLimit(options)) · modos: \(options.modes.map(\.rawValue).joined(separator: ",")) · paralelo: \(options.concurrency)", quiet: options.quiet)

    var remaining = definitions
    var pass = 0
    while !remaining.isEmpty && pass < options.maxAttempts {
        pass += 1
        log("— passada \(pass) — \(remaining.count) fonte(s)", quiet: options.quiet)
        var failed: [SourceDefinition] = []
        for batch in stride(from: 0, to: remaining.count, by: options.concurrency).map({ Array(remaining[$0..<min($0 + options.concurrency, remaining.count)]) }) {
            await withTaskGroup(of: (String, Bool).self) { group in
                for definition in batch {
                    group.addTask {
                        let file = await harvestSource(definition: definition, router: router, options: options, directory: directory)
                        let failedNow = file?.status == "failed" && (file?.attempts ?? 0) < options.maxAttempts
                        return (definition.id, failedNow)
                    }
                }
                var results: [(String, Bool)] = []
                for await result in group { results.append(result) }
                for (id, failedNow) in results {
                    if failedNow, let definition = definitions.first(where: { $0.id == id }) {
                        failed.append(definition)
                    }
                    progress.advance("\(id) \(failedNow ? "falhou (tenta de novo)" : "ok")")
                }
            }
        }
        remaining = failed
        if remaining.isEmpty { break }
    }
    if !remaining.isEmpty {
        log("Sem resposta depois de \(options.maxAttempts) tentativas: \(remaining.map(\.id).joined(separator: ", "))", quiet: options.quiet)
    }
}

if options.noAssemble {
    log("JSON final não remontado (--no-assemble)", quiet: options.quiet)
} else {
    let output = try assemble(directory: directory, catalogURL: catalogURL, options: options)
    log("JSON final: \(output.path)", quiet: options.quiet)
    if let limit = options.verifyMetadata {
        try await verifyFlagMetadata(limit: limit, router: router, options: options, directory: directory)
    }
}
