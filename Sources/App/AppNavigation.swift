import Foundation
import Observation

/// Aba aberta e o que precisa de navegação entre telas (notificações, atalhos, links).
@MainActor
@Observable
final class AppNavigation {
    static let shared = AppNavigation()

    enum Tab: Hashable { case library, updates, history, browse, settings }

    var tab: Tab = .library
    /// Obra a abrir na biblioteca (Spotlight, link `mangacademy://obra/...`).
    var pendingMangaId: String?
    /// Última vez que a aba Novidades foi aberta (o selo conta o que veio depois).
    var updatesLastViewed: Date {
        didSet { UserDefaults.standard.set(updatesLastViewed, forKey: "updates_last_viewed") }
    }

    private init() {
        updatesLastViewed = UserDefaults.standard.object(forKey: "updates_last_viewed") as? Date ?? .distantPast
    }
}
