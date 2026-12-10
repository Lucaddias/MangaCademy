import Foundation

/// Páginas de listagem (Populares e busca) recentes, em memória.
/// Voltar ao Explorar, trocar de aba ou repetir a busca em poucos minutos reaproveita a
/// mesma resposta em vez de pedir de novo a todas as fontes. "Recentes" fica de fora:
/// ali o que importa é a novidade. Puxar para atualizar ignora o cache.
@MainActor
final class CatalogPageCache {
    static let shared = CatalogPageCache()

    struct Key: Hashable {
        let sourceId: String
        let mode: CatalogFeed.Mode
        let filter: LanguageFilter
        let page: Int
    }

    private struct Entry {
        let page: SourceMangaPage
        let savedAt: Date
    }

    private let ttl: TimeInterval
    private let limit: Int
    private let now: () -> Date
    private var entries: [Key: Entry] = [:]

    init(ttl: TimeInterval = 10 * 60, limit: Int = 400, now: @escaping () -> Date = Date.init) {
        self.ttl = ttl
        self.limit = limit
        self.now = now
    }

    static func key(sourceId: String, mode: CatalogFeed.Mode, filter: LanguageFilter, page: Int) -> Key? {
        guard mode != .latest else { return nil }
        return Key(sourceId: sourceId, mode: mode, filter: filter, page: page)
    }

    func page(for key: Key) -> SourceMangaPage? {
        guard let entry = entries[key] else { return nil }
        guard now().timeIntervalSince(entry.savedAt) < ttl else {
            entries[key] = nil
            return nil
        }
        return entry.page
    }

    func store(_ page: SourceMangaPage, for key: Key) {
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
    func invalidate(sourceIds: Set<String>, mode: CatalogFeed.Mode, filter: LanguageFilter) {
        entries = entries.filter { key, _ in
            !sourceIds.contains(key.sourceId) || key.mode != mode || key.filter != filter
        }
    }

    func removeAll() { entries.removeAll() }
}
