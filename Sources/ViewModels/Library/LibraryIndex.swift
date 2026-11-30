/// Quais obras do catálogo já estão na biblioteca (por qualquer uma das fontes salvas).
struct LibraryIndex {
    private var byRef: [String: Manga] = [:]

    init(_ favorites: [Manga]) {
        for manga in favorites where manga.isFavorite {
            byRef[manga.id] = manga
            for ref in UnifiedWork.refs(fromJSON: manga.sourcesJSON) where byRef[ref.id] == nil {
                byRef[ref.id] = manga
            }
        }
    }

    func manga(for work: UnifiedWork) -> Manga? {
        if let manga = byRef[work.id] { return manga }
        return work.refs.lazy.compactMap { byRef[$0.id] }.first
    }
}
