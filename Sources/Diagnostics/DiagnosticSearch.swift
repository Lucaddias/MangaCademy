import Foundation

/// Acompanha uma busca até carregar o resultado e até uma obra ser aberta.
@MainActor
final class DiagnosticSearch {
    private var results: OperationalDiagnostics.Operation?
    private var selection: OperationalDiagnostics.Operation?
    private var leaveTask: Task<Void, Never>?

    func start(screen: StaticString, search: Bool) {
        leaveTask?.cancel()
        finish(.abandoned)
        let diagnostics = OperationalDiagnostics.shared
        results = diagnostics.begin(search ? "search_first_results" : "catalog_first_results", screen: screen)
        if search { selection = diagnostics.begin("search_open_work", screen: screen) }
    }

    func loaded(_ result: DiagnosticEvent.Result?) {
        guard let result, let results else { return }
        OperationalDiagnostics.shared.end(results, result)
        self.results = nil
        if result != .success {
            OperationalDiagnostics.shared.end(selection, result)
            selection = nil
        }
    }

    func openedWork() {
        loaded(.success)
        finish(.success)
        leaveTask?.cancel()
    }

    func leave() {
        guard results != nil || selection != nil else { return }
        leaveTask?.cancel()
        // A notificação de saída pode preceder a entrada no destino durante a transição nativa.
        leaveTask = Task { [self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            finish(.abandoned)
            leaveTask = nil
        }
    }

    func reappear() { leaveTask?.cancel() }

    private func finish(_ result: DiagnosticEvent.Result) {
        let diagnostics = OperationalDiagnostics.shared
        diagnostics.end(results, result)
        diagnostics.end(selection, result)
        results = nil
        selection = nil
    }
}
