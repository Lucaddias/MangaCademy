import SwiftUI
import SwiftData
import UIKit
import UserNotifications

@main
struct MihonReaderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    private let store: (container: ModelContainer, didReset: Bool)

    init() {
        ImageDiskStore.session = ImageDiskStore.makeSession(protocols: [InsecureRequestUpgrader.self])
        store = ModelStore.openRecovering()
        AppStore.container = store.container
        ImageDiskStore.shared.migrateLegacyCache()
        Self.trimImageCache()
        // Já na abertura: os backups antigos saem de Documentos mesmo sem abrir a tela de backup.
        _ = BackupManager.backupsDirectory
        BackupManager.clearExports()
    }

    var body: some Scene {
        WindowGroup {
            RootView(storeWasReset: store.didReset)
                .task {
                    if store.didReset {
                        OperationalDiagnostics.shared.system([
                            DiagnosticEvent(kind: .system, name: "model_store_recovered", count: 1)
                        ])
                    }
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    OperationalDiagnostics.shared.sceneActive(phase == .active)
                }
        }
        .modelContainer(store.container)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { Self.trimImageCache() }
        }
    }

    /// Mantém o cache de capas abaixo do teto (as páginas lidas têm o próprio limite).
    private static func trimImageCache() {
        Task.detached(priority: .utility) { ImageDiskStore.shared.trim() }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Orientações permitidas agora (o leitor trava a orientação por obra).
    static var orientationLock: UIInterfaceOrientationMask = .all

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Theme.applyAppearance()
        SystemDiagnostics.shared.update(enabled: OperationalDiagnostics.shared.isEnabled)
        BackgroundTasks.register()
        BackgroundTasks.scheduleLibraryUpdate()
        BackgroundTasks.scheduleBackup()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { MainActor.assumeIsolated { AppLinks.handle(item) } }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    /// Mostra o aviso mesmo com o app aberto.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// Tocar no aviso de capítulos novos abre a aba Novidades.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { AppNavigation.shared.tab = .updates }
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientationLock
    }

    /// Trava (ou libera) a rotação da tela.
    @MainActor
    static func lockOrientation(_ mask: UIInterfaceOrientationMask) {
        orientationLock = mask
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
            windowScene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}
