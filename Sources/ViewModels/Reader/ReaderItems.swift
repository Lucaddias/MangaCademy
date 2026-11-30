import Foundation

/// Um capítulo carregado no leitor.
struct ReaderSegment: Equatable {
    let chapterIndex: Int
    let pages: [SourcePageItem]
}

/// Item da lista do leitor: páginas de vários capítulos encadeados e as transições entre eles.
enum ReaderItem: Identifiable, Hashable {
    case page(chapterIndex: Int, page: SourcePageItem, count: Int)
    /// Fim do capítulo `from`; `to` é o próximo na ordem de leitura (nil = não há).
    case transition(from: Int, to: Int?)
    /// Antes do primeiro capítulo carregado: leva ao anterior.
    case previous(chapterIndex: Int, to: Int)

    var id: String {
        switch self {
        case .page(let chapter, let page, _): return "\(chapter)-\(page.pageNumber)"
        case .transition(let from, _): return "t\(from)"
        case .previous(let chapter, _): return "p\(chapter)"
        }
    }

    var chapterIndex: Int {
        switch self {
        case .page(let chapter, _, _): return chapter
        case .transition(let from, _): return from
        case .previous(let chapter, _): return chapter
        }
    }

    var page: SourcePageItem? {
        if case .page(_, let page, _) = self { return page }
        return nil
    }
}

/// O que fica numa tela do modo paginado: uma página, duas lado a lado ou uma transição.
struct ReaderDisplayItem: Identifiable {
    let items: [ReaderItem]
    var id: String { items[0].id }
}

/// Buracos na numeração de capítulos.
enum ChapterGaps {
    /// Capítulos inteiros que faltam entre dois números (em qualquer ordem). Números
    /// desconhecidos (≤ 0) não contam.
    static func missing(between a: Double, and b: Double) -> Int {
        guard a > 0, b > 0 else { return 0 }
        let low = floor(min(a, b)), high = floor(max(a, b))
        return max(0, Int(high - low) - 1)
    }
}

/// Capítulo a abrir direto da biblioteca ("continuar lendo").
struct LibraryReadingTarget: Identifiable {
    let mangaId: String
    let title: String
    let coverUrl: String?
    let chapters: [SourceChapterItem]
    let index: Int
    var id: String { "\(mangaId)#\(index)" }
}
