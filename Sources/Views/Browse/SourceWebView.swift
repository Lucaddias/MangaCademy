import SwiftUI
import WebKit

/// Abre o site da fonte numa WebView com o mesmo User-Agent do app. O usuário passa pela
/// verificação do Cloudflare (ou faz login) e os cookies vão para as requisições do app.
struct SourceWebView: View {
    let title: String
    let url: URL
    /// Chamado ao fechar, depois de copiar os cookies.
    var onDone: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var session: SourceWebSession?
    @State private var isLoading = true
    @State private var cleared = false
    @State private var host: String?

    var body: some View {
        NavigationStack {
            Group {
                if let session {
                    WebViewRepresentable(url: url, session: session, isLoading: $isLoading, host: $host) { cleared = true }
                } else {
                    Color.clear
                }
            }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if isLoading { ProgressView() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Concluído") {
                            OperationalDiagnostics.shared.activate("source_close_web")
                            finish()
                        }
                        .diagnosticControl("source_close_web")
                    }
                }
                .safeAreaInset(edge: .top) {
                    VStack(spacing: 2) {
                        Text(cleared
                             ? "Verificação concluída. Toque em Concluído para voltar."
                             : "Se aparecer uma verificação, conclua-a e toque em Concluído.")
                            .foregroundStyle(cleared ? Theme.positive : Theme.inkSecondary)
                        // O título é o nome da fonte; o endereço mostra onde a página está de verdade.
                        if let host {
                            Label(host, systemImage: "lock")
                                .foregroundStyle(Theme.inkTertiary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                        .padding(8)
                        .background(.bar)
                }
        }
        .onAppear { if session == nil { session = SourceWebSession(url: url) } }
        .onDisappear {
            // Fechou arrastando a folha: o login feito também vale.
            if let session { Task { await session.copyCookiesToApp() } }
        }
        .diagnosticScreen("source_browser")
    }

    private func finish() {
        Task { @MainActor in
            await session?.copyCookiesToApp()
            onDone()
            dismiss()
        }
    }
}

private struct WebViewRepresentable: UIViewRepresentable {
    let url: URL
    let session: SourceWebSession
    @Binding var isLoading: Bool
    @Binding var host: String?
    var onCleared: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = session.store
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = HTTPClient.browserUserAgent
        view.allowsBackForwardNavigationGestures = true
        view.navigationDelegate = context.coordinator
        // Cookies que o app já tem (de verificações anteriores) também valem na WebView.
        // Sem esperar a confirmação: o WebKit aplica na ordem, e a página não fica presa a isso.
        let store = session.store.httpCookieStore
        for cookie in HTTPCookieStorage.shared.cookies(for: url) ?? [] { store.setCookie(cookie, completionHandler: nil) }
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: WebViewRepresentable
        private var operation: OperationalDiagnostics.Operation?
        /// Ainda no carregamento inicial: os redirecionamentos são do próprio site da fonte.
        private var isFirstLoad = true

        init(_ parent: WebViewRepresentable) { self.parent = parent }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            switch WebNavigationPolicy.decide(navigationAction.request.url, mainFrame: navigationAction.targetFrame?.isMainFrame ?? true) {
            case .allow:
                return .allow
            case .cancel:
                return .cancel
            case .upgrade(let url):
                webView.load(URLRequest(url: url))
                return .cancel
            }
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            if isFirstLoad { parent.session.trustRedirect(to: webView.url) }
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            parent.host = webView.url?.host
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            OperationalDiagnostics.shared.end(operation, .cancelled)
            operation = OperationalDiagnostics.shared.begin("webview_page_load", screen: "source_browser")
            parent.isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finish(.success)
            isFirstLoad = false
            // A página de desafio se chama "Just a moment..."; quando sai dela e há cf_clearance, passou.
            guard webView.title?.localizedCaseInsensitiveContains("just a moment") != true else { return }
            Task { @MainActor [parent] in
                guard await parent.session.cookiesForApp().contains(where: { $0.name == "cf_clearance" }) else { return }
                await parent.session.copyCookiesToApp()
                parent.onCleared()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finish(.classify(error))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finish(.classify(error))
        }

        private func finish(_ result: DiagnosticEvent.Result) {
            OperationalDiagnostics.shared.end(operation, result)
            operation = nil
            parent.isLoading = false
        }
    }
}
