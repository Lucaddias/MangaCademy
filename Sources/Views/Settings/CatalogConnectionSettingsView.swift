// Fora do binário enquanto NEXUS_INTEGRATION não estiver definido (build do TestFlight sem sincronização nem cifra própria).
#if NEXUS_INTEGRATION
import SwiftUI
import AuthenticationServices

struct CatalogConnectionSettingsView: View {
    var body: some View {
        Form { NexusConnectionSection() }
            .themedList()
            .navigationTitle("Conta do catálogo")
            .navigationBarTitleDisplayMode(.inline)
            .hidesTabBar()
            .diagnosticScreen("catalog_connection_settings")
    }
}

private struct NexusConnectionSection: View {
    @AppStorage("nexus.connection.clientID") private var clientID = ""
    @State private var nexus = NexusConnection.shared
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Section {
            if let profile = nexus.profile {
                LabeledContent("Conta Nexus", value: profile.name)
                Button("Desconectar", role: .destructive) {
                    OperationalDiagnostics.shared.activate("catalog_connection_disconnect")
                    perform { try await nexus.disconnect() }
                }
                .diagnosticControl("catalog_connection_disconnect")
            } else {
                TextField("Client ID do MangaCademy", text: $clientID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Conectar com Nexus") {
                    OperationalDiagnostics.shared.activate("catalog_connection_connect")
                    perform {
                        let authorization = try NexusConnection.authorization(clientID: clientID)
                        let callback = try await OAuthSession.start(url: authorization.url, scheme: NexusConnection.callbackURL.scheme!)
                        try await nexus.connect(authorization, callback: callback)
                    }
                }
                .diagnosticControl("catalog_connection_connect")
                .disabled(clientID.trimmed.isEmpty)
            }
            if nexus.queuedCount > 0 {
                LabeledContent("Atividades pendentes", value: "\(nexus.queuedCount)")
            }
            if let error = nexus.syncError {
                Text(error).font(.footnote).foregroundStyle(Theme.inkSecondary)
                if nexus.profile != nil {
                    Button("Tentar sincronizar novamente") {
                        OperationalDiagnostics.shared.activate("catalog_connection_retry_sync")
                        nexus.resumeSync()
                    }
                    .diagnosticControl("catalog_connection_retry_sync")
                }
            }
        } header: {
            Text("Nexus")
        } footer: {
            if nexus.profile == nil {
                Text("Sincroniza favoritos e capítulos lidos a partir da conexão. Cadastre o MangaCademy na Nexus com o redirecionamento \(NexusConnection.callbackURL.absoluteString).")
            }
        }
        .disabled(busy)
        .alert("Nexus", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { OperationalDiagnostics.shared.activate("catalog_connection_dismiss_error") }
        } message: {
            Text(message ?? "")
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await operation()
            } catch {
                if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                    message = error.localizedDescription
                }
            }
        }
    }
}

/// `ASWebAuthenticationSession` com async/await.
@MainActor
private enum OAuthSession {
    private enum Failure: String, LocalizedError {
        case alreadyRunning = "Já existe uma autorização em andamento."
        case missingCallback = "A autorização não retornou ao app."
        case couldNotStart = "Não foi possível abrir a autorização."

        var errorDescription: String? { rawValue }
    }

    private static var current: ASWebAuthenticationSession?
    private static var currentID: UUID?
    private static let anchor = Anchor()

    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }

    static func start(url: URL, scheme: String) async throws -> URL {
        guard current == nil else { throw Failure.alreadyRunning }
        return try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callback, error in
                Task { @MainActor in
                    guard currentID == id else { return }
                    current = nil
                    currentID = nil
                    if let callback { continuation.resume(returning: callback) } else { continuation.resume(throwing: error ?? Failure.missingCallback) }
                }
            }
            session.presentationContextProvider = anchor
            current = session
            currentID = id
            if !session.start() {
                current = nil
                currentID = nil
                continuation.resume(throwing: Failure.couldNotStart)
            }
        }
    }
}
#endif
