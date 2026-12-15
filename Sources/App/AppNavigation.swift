import Foundation
import Observation
import SwiftUI

/// Aba aberta e o que precisa de navegação entre telas (notificações, atalhos, links).
@MainActor
@Observable
final class AppNavigation {
    static let shared = AppNavigation()

    enum Tab: CaseIterable, Hashable {
        case library, updates, history, browse, settings

        var diagnosticControlID: StaticString {
            switch self {
            case .library: "tab_library"
            case .updates: "tab_updates"
            case .history: "tab_history"
            case .browse: "tab_browse"
            case .settings: "tab_settings"
            }
        }
    }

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

extension View {
    /// Controla a visibilidade da barra de abas nesta tela.
    @ViewBuilder
    func tabBarVisibility(_ visibility: Visibility) -> some View {
        if #available(iOS 18, *) {
            toolbarVisibility(visibility, for: .tabBar)
        } else {
            toolbar(visibility, for: .tabBar)
        }
    }

    /// Esconde a barra de abas ao entrar em uma tela secundária.
    func hidesTabBar() -> some View {
        tabBarVisibility(.hidden)
    }
}
