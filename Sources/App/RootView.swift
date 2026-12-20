import SwiftUI
import SwiftData
import CoreSpotlight

public struct RootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @State private var launchAlert: LaunchAlert?
    @State private var appLock = AppLock.shared
    @State private var onboardingDismissed = AppSettings.shared.onboardingDone
    @State private var navigation = AppNavigation.shared
    @State private var appSettings = AppSettings.shared
    private let diagnostics = OperationalDiagnostics.shared
    /// Contado só quando os dados mudam, e não a cada redesenho da tela.
    @State private var updatesBadge = 0
    @State private var badgeRevision = 0
    @Query(filter: #Predicate<Manga> { $0.isFavorite == true }) private var favorites: [Manga]

    public init(storeWasReset: Bool = false) {
        _launchAlert = State(initialValue: storeWasReset ? .storeReset : nil)
    }

    private enum LaunchAlert {
        case storeReset, diagnosticsConsent

        var title: LocalizedStringKey {
            switch self {
            case .storeReset: "Dados recriados"
            case .diagnosticsConsent: "Compartilhar diagnósticos?"
            }
        }
    }

    private var canOfferDiagnostics: Bool {
        scenePhase == .active && onboardingDismissed && !appLock.locked
            && launchAlert == nil && diagnostics.shouldRequestConsent
    }

    private var alertPresented: Binding<Bool> {
        Binding(get: { launchAlert != nil }, set: { if !$0 { launchAlert = nil } })
    }

    private struct SpotlightInputs: Equatable {
        let count: Int
        let hidden: Bool
    }

    private struct BadgeInputs: Equatable {
        let revision: Int
        let lastViewed: Date
    }

    public var body: some View {
        TabView(selection: Binding(
            get: { navigation.tab },
            set: { tab in
                if tab != navigation.tab { OperationalDiagnostics.shared.activate(tab.diagnosticControlID) }
                navigation.tab = tab
            }
        )) {
            LibraryView()
                .tabItem {
                    Label("Biblioteca", systemImage: "books.vertical")
                }
                .tag(AppNavigation.Tab.library)

            UpdatesView()
                .tabItem {
                    Label("Novidades", systemImage: "bell")
                }
                .badge(updatesBadge)
                .tag(AppNavigation.Tab.updates)

            HistoryView()
                .tabItem {
                    Label("Histórico", systemImage: "clock")
                }
                .tag(AppNavigation.Tab.history)

            BrowseView()
                .tabItem {
                    Label("Explorar", systemImage: "safari")
                }
                .tag(AppNavigation.Tab.browse)

            SettingsView()
                .tabItem {
                    Label("Ajustes", systemImage: "gearshape")
                }
                .tag(AppNavigation.Tab.settings)
        }
        .preferredColorScheme(appSettings.colorScheme)
        .sheet(
            isPresented: Binding(get: { !appSettings.onboardingDone }, set: { if !$0 { appSettings.onboardingDone = true } }),
            onDismiss: { onboardingDismissed = true }
        ) {
            OnboardingView()
        }
        .task(id: canOfferDiagnostics) {
            guard canOfferDiagnostics else { return }
            // Dá tempo para a transição do onboarding ou do alerta de recuperação terminar.
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled, canOfferDiagnostics else { return }
            launchAlert = .diagnosticsConsent
        }
        .onOpenURL { AppLinks.open($0) }
        .task(id: BadgeInputs(revision: badgeRevision, lastViewed: navigation.updatesLastViewed)) {
            let cutoff = max(navigation.updatesLastViewed, Date().addingTimeInterval(-30 * 86_400))
            do {
                try await Task.sleep(for: .milliseconds(120))
                let entries = try await UpdatesFeed.load(container: modelContext.container, since: cutoff, onlyUnread: true)
                try Task.checkCancellation()
                updatesBadge = entries.count
                UpdateNotifier.setBadge(updatesBadge)
            } catch {
                // Conserva o último resultado até a próxima gravação.
            }
        }
        .onReceive(UpdatesFeed.changes) { badgeRevision += 1 }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
            AppLinks.go(to: .work(id: id))
        }
        .task(id: SpotlightInputs(count: favorites.count, hidden: appSettings.protection.hidesContent)) {
            AppLinks.indexLibrary(favorites, hidden: appSettings.protection.hidesContent)
        }
        .task { await SourceWebSession.purgeLegacyStoreOnce() }
        // Grafo obra → fontes: carrega cedo (fora da thread principal) para o primeiro detalhe não esperar.
        .task { _ = await WorkGraph.shared() }
        .task { NexusIntegration.resumeSync() }
        .task {
            if scenePhase == .active { await LibraryUpdater.shared.checkRecentOnOpen(context: modelContext) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                BackgroundTasks.catchUpIfNeeded(context: modelContext)
                DownloadManager.shared.pump()
                NexusIntegration.resumeSync()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NetworkMonitor.changed).receive(on: RunLoop.main)) { _ in
            DownloadManager.shared.pump()
            if scenePhase == .active {
                Task { await LibraryUpdater.shared.checkRecentOnOpen(context: modelContext) }
            }
            NexusIntegration.resumeSync()
        }
        .alert(launchAlert?.title ?? "", isPresented: alertPresented, presenting: launchAlert) { alert in
            switch alert {
            case .storeReset:
                Button("OK", role: .cancel) { diagnostics.activate("acknowledge_store_reset") }
            case .diagnosticsConsent:
                Button("Compartilhar diagnósticos") { diagnostics.setEnabled(true) }
                Button("Agora não", role: .cancel) { diagnostics.setEnabled(false) }
            }
        } message: { alert in
            switch alert {
            case .storeReset:
                Text("Não foi possível abrir a biblioteca salva neste aparelho, então ela foi recriada vazia. Uma cópia do arquivo antigo ficou guardada no app.")
            case .diagnosticsConsent:
                Text("Ajude a melhorar o MangaCademy compartilhando tempos de carregamento, uso de telas e botões e falhas. O envio é sem nome, conta ou histórico de leitura. Você pode mudar sua escolha em Ajustes.")
            }
        }
    }
}

/// Sincronização com a conta Nexus só existe com NEXUS_INTEGRATION; sem ela, não faz nada.
enum NexusIntegration {
    @MainActor static func resumeSync() {
        #if NEXUS_INTEGRATION
        NexusConnection.shared.resumeSync()
        #endif
    }
}
