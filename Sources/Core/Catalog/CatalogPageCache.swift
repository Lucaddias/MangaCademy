import Foundation

/// Páginas de listagem (Populares e busca) recentes, em memória.
/// Voltar ao Explorar, trocar de aba ou repetir a busca em poucos minutos reaproveita a
/// mesma resposta em vez de pedir de novo a todas as fontes. "Recentes" fica de fora:
/// ali o que importa é a novidade. Puxar para atualizar ignora o cache.
@MainActor
final class CatalogPageCache {
    static let shared = CatalogPageCache()

    private struct Entry {
        let page: SourceMangaPage
        let savedAt: Date
    }

    private let ttl: TimeInterval
    private let limit: Int
    private let now: () -> Date
    private var entries: [String: Entry] = [:]

    init(ttl: TimeInterval = 10 * 60, limit: Int = 400, now: @escaping () -> Date = Date.init) {
        self.ttl = ttl
        self.limit = limit
        self.now = now
    }

    static func key(sourceId: String, mode: CatalogFeed.Mode, page: Int) -> String? {
        switch mode {
        case .popular: return "\(sourceId)|popular|\(page)"
        case .search(let query): return "\(sourceId)|search:\(TitleKey.normalize(query))|\(page)"
        case .latest: return nil
        }
    }

    func page(for key: String) -> SourceMangaPage? {
        guard let entry = entries[key] else { return nil }
        guard now().timeIntervalSince(entry.savedAt) < ttl else {
            entries[key] = nil
            return nil
        }
        return entry.page
    }

    func store(_ page: SourceMangaPage, for key: String) {
        // Página vazia pode ser falha passageira da fonte: não vale guardar.
        guard !page.items.isEmpty else { return }
        if entries.count >= limit {
            let current = now()
            entries = entries.filter { current.timeIntervalSince($0.value.savedAt) < ttl }
            if entries.count >= limit, let oldest = entries.min(by: { $0.value.savedAt < $1.value.savedAt })?.key {
                entries[oldest] = nil
            }
        }
        entries[key] = Entry(page: page, savedAt: now())
    }

    /// Esquece as páginas das fontes indicadas no modo indicado (atualização manual).
    func invalidate(sourceIds: Set<String>, mode: CatalogFeed.Mode) {
        entries = entries.filter { key, _ in
            guard let sourceId = key.split(separator: "|", maxSplits: 1).first.map(String.init),
                  sourceIds.contains(sourceId) else { return true }
            return Self.key(sourceId: sourceId, mode: mode, page: 0).map { prefix in
                !key.hasPrefix(String(prefix.dropLast(1)))
            } ?? true
        }
    }

    func removeAll() { entries.removeAll() }
}
