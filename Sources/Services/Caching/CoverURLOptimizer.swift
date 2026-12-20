import Foundation

/// Troca a URL da capa pela menor variante que o próprio servidor oferece e que ainda fica nítida
/// na grade (célula de até 130 pt, ~390 px). Muitas fontes servem a capa original (centenas de KB,
/// às vezes vários MB), mas a grade e a impressão digital (96 px) não precisam disso.
///
/// Só reescreve padrões conferidos nos servidores reais; o resto fica como está.
/// Quem baixa (`ImageDiskStore`) separa as versões no cache e volta para a original se a
/// miniatura falhar.
public enum CoverURLOptimizer {
    /// Largura mínima pedida (px). Fontes com tamanhos fixos usam o menor ≥ isso, quando há.
    public static let targetWidth = 360
    /// No `srcset` das capas, a menor variante com pelo menos esta largura (o Madara gera 350 px).
    public static let minSrcsetWidth = 300

    /// URL da miniatura, ou nil se não há variante menor conhecida (ou o servidor já recusou).
    public static func thumbnail(for urlString: String) -> String? {
        guard let host = URL(string: urlString)?.host?.lowercased(), !isBlocked(host) else { return nil }
        if let declared = declaredThumbnails.object(forKey: urlString as NSString) {
            return declared as String
        }
        return rewrite(urlString)
    }

    private static let declaredThumbnails: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 1_024
        return cache
    }()

    /// O HTML informa a miniatura, mas a referência persistida continua sendo a capa original.
    static func registerThumbnail(_ thumbnail: String, for original: String) {
        guard thumbnail != original, let url = URL(string: thumbnail),
              let scheme = url.scheme, ["http", "https"].contains(scheme.lowercased()), url.host != nil else { return }
        declaredThumbnails.setObject(thumbnail as NSString, forKey: original as NSString)
    }

    static func rewrite(_ urlString: String) -> String? {
        guard var components = URLComponents(string: urlString),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host?.lowercased() else { return nil }
        let path = components.percentEncodedPath

        switch true {
        // MangaDex e NamiComi (mesma API): `<arquivo>.256.jpg` tem ~40 KB; a original chega a 9 MB.
        // A grade do MangaDex já usava 256.
        case host == "uploads.mangadex.org" || host == "uploads.namicomi.com":
            guard path.hasPrefix("/covers/"), !path.hasSuffix(".256.jpg"), !path.hasSuffix(".512.jpg") else { return nil }
            components.percentEncodedPath = path + ".256.jpg"

        // Blogger (ZeistManga e blogs): o tamanho vai na URL; `-rj` pede JPEG (PNG de 300 KB vira ~50 KB).
        case host == "blogger.googleusercontent.com" || host.hasSuffix(".bp.blogspot.com"):
            guard let resized = bloggerThumbnail(path) else { return nil }
            components.percentEncodedPath = resized

        // Webtoons: sem `type` vem o JPEG original; `q70` é o que o próprio site usa nas listas.
        case host.hasSuffix(".pstatic.net") && host.contains("webtoon-phinf"):
            var items = components.queryItems ?? []
            // Outros tipos (`a92`, `f160_151`...) já são recortes pequenos; `q50` já é mais leve.
            if let type = items.first(where: { $0.name == "type" })?.value,
               !type.hasPrefix("q") || (Int(type.dropFirst()) ?? 0) <= 70 { return nil }
            items.removeAll { $0.name == "type" }
            items.append(URLQueryItem(name: "type", value: "q70"))
            components.queryItems = items

        // Jetpack (i0.wp.com): redimensiona sob demanda; só quando a URL ainda não pede tamanho.
        case ["i0.wp.com", "i1.wp.com", "i2.wp.com", "i3.wp.com"].contains(host):
            var items = components.queryItems ?? []
            guard !items.contains(where: { ["w", "h", "resize", "fit"].contains($0.name) }) else { return nil }
            items.append(URLQueryItem(name: "w", value: "\(targetWidth)"))
            components.queryItems = items

        // Asura Scans: o CDN (Cloudflare) tem Image Resizing ligado. A original é WebP de ~100–300 KB
        // (ou GIF animado de vários MB); a 360 px vira ~20–50 KB. `anim=false` fica só no primeiro
        // quadro, que é o que a grade e a impressão digital mostram.
        case host == "cdn.asurascans.com":
            guard path.hasPrefix("/asura-images/covers/"),
                  components.percentEncodedQuery?.nilIfEmpty == nil else { return nil }
            let options = "width=\(targetWidth),quality=75,format=auto,anim=false"
            components.percentEncodedPath = "/cdn-cgi/image/\(options)\(path)"

        // GlobalComix: a capa grande (540 px) vira `_medium.webp` (400 px, ~35% menos bytes) no
        // mesmo caminho; o CDN redireciona as duas para a mesma transformação interna.
        case host == "globalcomix.com":
            let largeSuffix = "_large.webp"
            guard path.hasPrefix("/img/processed/comic-cover/"), path.hasSuffix(largeSuffix) else { return nil }
            components.percentEncodedPath = String(path.dropLast(largeSuffix.count)) + "_medium.webp"

        default:
            return nil
        }
        guard let result = components.string, result != urlString else { return nil }
        return result
    }

    /// `/img/b/<id>/s1600/capa.png` → `/img/b/<id>/w360-rj/capa.png`;
    /// `/img/a/<id>=s1600` → `/img/a/<id>=w360-rj`. Mantém quando já é pequena.
    static func bloggerThumbnail(_ path: String) -> String? {
        let target = "w\(targetWidth)-rj"
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count >= 3, isBloggerSize(parts[parts.count - 2]) {
            guard needsShrink(parts[parts.count - 2]) else { return nil }
            parts[parts.count - 2] = target
            return parts.joined(separator: "/")
        }
        if let eq = path.lastIndex(of: "="), !path[eq...].contains("/") {
            guard needsShrink(String(path[path.index(after: eq)...])) else { return nil }
            return String(path[..<eq]) + "=" + target
        }
        return nil
    }

    /// Segmentos como `s1600`, `w600`, `s0`, `w640-h400-p-k-no-nu`, `s1600-rw`.
    private static func isBloggerSize(_ segment: String) -> Bool {
        guard let first = segment.first, "swh".contains(first) else { return false }
        return segment.dropFirst().first?.isNumber == true
    }

    /// `s0`/`d` (original) ou largura acima do alvo. Sem número reconhecível: não mexe.
    private static func needsShrink(_ size: String) -> Bool {
        let options = size.split(separator: "-")
        guard let head = options.first, let kind = head.first, "swh".contains(kind),
              let value = Int(head.dropFirst()) else { return false }
        if value == 0 { return true }
        return value > targetWidth
    }

    // MARK: - Servidores que recusam a miniatura

    private static let lock = NSLock()
    private static var failures: [String: Int] = [:]
    /// Falhas da miniatura (com a original funcionando) antes de parar de tentar naquele domínio.
    static let maxFailures = 3

    /// A miniatura falhou mas a original veio: depois de algumas vezes, o domínio volta à original
    /// (evita pagar a requisição extra em toda capa).
    public static func recordFailure(host: String?) {
        guard let host = host?.lowercased() else { return }
        lock.withLock { failures[host, default: 0] += 1 }
    }

    static func isBlocked(_ host: String) -> Bool {
        lock.withLock { failures[host, default: 0] >= maxFailures }
    }

    /// Para testes.
    static func resetFailures() {
        lock.withLock { failures.removeAll() }
    }
}
