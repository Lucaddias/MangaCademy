import Observation

/// Carrega a imagem de uma página do leitor no tamanho da tela.
@MainActor
@Observable
final class ReaderPageLoader {
    private(set) var image: ReaderImage?
    private(set) var failed = false

    func load(_ page: SourcePageItem, maxPixelWidth: Int, cropBorders: Bool) async {
        failed = false
        if let loaded = await ImageCache.shared.loadForDisplay(
            urlString: page.imageUrl, referer: page.referer, maxPixelWidth: maxPixelWidth, cropBorders: cropBorders
        ) {
            image = loaded
        } else if !Task.isCancelled {
            failed = true
        }
    }
}
