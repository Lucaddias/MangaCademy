import Foundation

/// Quais páginas pré-carregar: só o que o leitor provavelmente vai ver logo.
enum ReaderPreloadPolicy {
    /// Páginas à frente. Na Economia de dados, no máximo 2 (o resto chega quando aparecer).
    static func pagesAhead(setting: Int, onlyOnWifi: Bool, onWifi: Bool, dataSaver: Bool) -> Int {
        guard setting > 0, !onlyOnWifi || onWifi else { return 0 }
        return dataSaver ? min(setting, 2) : setting
    }

    /// Páginas da tela atual mais as `ahead` seguintes. As do próximo capítulo só entram
    /// quando falta no máximo uma página para acabar o atual: quem para no meio não paga por elas.
    /// A tela atual fica na lista para o download dela não ser cancelado ao avançar a janela.
    static func window(items: [ReaderItem], current: [ReaderItem], ahead: Int) -> [SourcePageItem] {
        guard ahead > 0, let last = current.last, let index = items.firstIndex(of: last) else { return [] }
        let chapter = last.chapterIndex
        let following = items.dropFirst(index + 1)
        let remaining = following.filter { $0.page != nil && $0.chapterIndex == chapter }.count
        let upcoming = following
            .filter { $0.page != nil }
            .prefix(ahead)
            .filter { $0.chapterIndex == chapter || remaining <= 1 }
        return (current + upcoming).compactMap(\.page)
    }
}

/// Mantém baixando só as páginas da janela atual: o que sai da janela (capítulo trocado,
/// página que passou rápido, leitor fechado) tem o download cancelado, salvo se a tela ainda
/// espera por ele. O que continua na janela segue baixando sem recomeçar.
@MainActor
final class ReaderPrefetcher {
    private var tasks: [String: Task<Void, Never>] = [:]
    private var tail: Task<Void, Never>?
    private let fetch: @Sendable (SourcePageItem) async -> Void

    init(fetch: @escaping @Sendable (SourcePageItem) async -> Void = { page in
        await ImageCache.shared.prefetch(urlString: page.imageUrl, referer: page.referer)
    }) {
        self.fetch = fetch
    }

    /// URLs com pré-carga ativa (ou já concluída) na janela atual.
    var activeURLs: Set<String> { Set(tasks.keys) }

    func update(_ pages: [SourcePageItem]) {
        // Páginas baixadas e da Fonte Local já estão no aparelho.
        let wanted = pages.filter { URL(string: $0.imageUrl)?.isFileURL == false }
        let urls = Set(wanted.map(\.imageUrl))
        for (url, task) in tasks where !urls.contains(url) {
            task.cancel()
            tasks[url] = nil
        }
        let fetch = self.fetch
        for page in wanted where tasks[page.imageUrl] == nil {
            let previous = tail
            // Uma de cada vez, na ordem de leitura, para não disputar banda com a página na tela.
            let task = Task {
                await previous?.value
                guard !Task.isCancelled else { return }
                await fetch(page)
            }
            tasks[page.imageUrl] = task
            tail = task
        }
    }

    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
        tail = nil
    }
}
