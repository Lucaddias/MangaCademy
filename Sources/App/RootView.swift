import SwiftUI
import SwiftData
import CoreSpotlight

public struct RootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @State private var showStoreResetAlert: Bool
    @State private var navigation = AppNavigation.shared
    @State private var appSettings = AppSettings.shared
    /// Contado só quando os dados mudam, e não a cada redesenho da tela.
    @State private var updatesBadge = 0
    @Query private var recentChapters: [Chapter]
    @Query(filter: #Predicate<Manga> { $0.isFavorite == true }) private var favorites: [Manga]

    public init(storeWasReset: Bool = false) {
        _showStoreResetAlert = State(initialValue: storeWasReset)
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        _recentChapters = Query(filter: #Predicate<Chapter> { $0.dateFetch.flatMap { $0 > cutoff } == true && !$0.isRead })
    }

    /// Capítulos novos e não lidos desde a última vez que a aba Novidades foi aberta.
    private var updatesBadgeCount: Int {
        let lastViewed = navigation.updatesLastViewed
        return UpdatesFeed.items(records: recentChapters, favorites: favorites)
            .filter { !$0.isRead && $0.date > lastViewed }
            .count
    }

    private struct BadgeInputs: Equatable {
        let records: Int
        let favorites: Int
        let lastViewed: Date
    }

    private var badgeInputs: BadgeInputs {
        BadgeInputs(records: recentChapters.count, favorites: favorites.count, lastViewed: navigation.updatesLastViewed)
    }

    public var body: some View {
        TabView(selection: $navigation.tab) {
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
        .modifier(AppLockModifier())
        .preferredColorScheme(appSettings.colorScheme)
        .sheet(isPresented: Binding(get: { !appSettings.onboardingDone }, set: { if !$0 { appSettings.onboardingDone = true } })) {
            OnboardingView()
        }
        .onOpenURL { AppLinks.open($0) }
        .task(id: badgeInputs) {
            updatesBadge = updatesBadgeCount
            UpdateNotifier.setBadge(updatesBadge)
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
            navigation.tab = .library
            navigation.pendingMangaId = id
        }
        .task(id: favorites.count) { AppLinks.indexLibrary(favorites) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                BackgroundTasks.catchUpIfNeeded(context: modelContext)
                DownloadManager.shared.pump()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NetworkMonitor.changed).receive(on: RunLoop.main)) { _ in
            DownloadManager.shared.pump()
        }
        .alert("Dados recriados", isPresented: $showStoreResetAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Não foi possível abrir a biblioteca salva neste aparelho, então ela foi recriada vazia. Uma cópia do arquivo antigo ficou guardada no app.")
        }
    }
}
