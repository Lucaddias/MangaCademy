import SwiftUI
import SwiftData
import LocalAuthentication
import CoreSpotlight
import UIKit

// MARK: - Segurança e aparência

@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    /// Pede Face ID/Touch ID (ou o código) ao abrir.
    var lockEnabled: Bool { didSet { defaults.set(lockEnabled, forKey: "security_lock") } }
    /// Minutos fora do app até pedir de novo (0 = sempre).
    var lockAfterMinutes: Int { didSet { defaults.set(lockAfterMinutes, forKey: "security_lock_after") } }
    /// Esconde o conteúdo no seletor de apps.
    var hideInSwitcher: Bool { didSet { defaults.set(hideInSwitcher, forKey: "security_hide_switcher") } }
    /// 0 = sistema, 1 = claro, 2 = escuro.
    var theme: Int { didSet { defaults.set(theme, forKey: "appearance_theme") } }
    var onboardingDone: Bool { didSet { defaults.set(onboardingDone, forKey: "onboarding_done") } }

    private init() {
        lockEnabled = defaults.bool(forKey: "security_lock")
        lockAfterMinutes = defaults.object(forKey: "security_lock_after") as? Int ?? 0
        hideInSwitcher = defaults.bool(forKey: "security_hide_switcher")
        theme = defaults.integer(forKey: "appearance_theme")
        onboardingDone = defaults.bool(forKey: "onboarding_done")
    }

    var colorScheme: ColorScheme? {
        switch theme {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch theme {
        case 1: return .light
        case 2: return .dark
        default: return .unspecified
        }
    }

    var protection: AppLock.Protection {
        AppLock.Protection(lockEnabled: lockEnabled, lockAfterMinutes: lockAfterMinutes, hideInSwitcher: hideInSwitcher)
    }

    static var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "código do aparelho"
        }
    }
}

// MARK: - Spotlight, atalhos e links

@MainActor
enum AppLinks {
    static let spotlightDomain = "com.lucadias.MihonReader.library"

    private static let spotlight = SpotlightLibrary(index: CSSearchableIndex.default())

    static func indexLibrary(_ mangas: [Manga], hidden: Bool) {
        spotlight.update(mangas, hidden: hidden)
    }

    enum Destination: Equatable {
        case tab(AppNavigation.Tab)
        case work(id: String)
    }

    /// Destino guardado enquanto o app está bloqueado (o mais recente vence).
    private(set) static var deferred: Destination?

    /// `mangacademy://biblioteca`, `novidades`, `historico`, `explorar`, `ajustes` ou `obra/<id>`.
    static func open(_ url: URL, lock: AppLock = .shared) {
        guard let destination = destination(for: url) else { return }
        go(to: destination, lock: lock)
    }

    static func go(to destination: Destination, lock: AppLock = .shared) {
        // Abrir a obra já faria pedidos à rede por trás da tela de bloqueio.
        guard !lock.locked else {
            deferred = destination
            return
        }
        switch destination {
        case .tab(let tab):
            AppNavigation.shared.tab = tab
        case .work(let id):
            AppNavigation.shared.tab = .library
            AppNavigation.shared.pendingMangaId = id
        }
    }

    static func openDeferred(lock: AppLock = .shared) {
        guard !lock.locked, let destination = deferred else { return }
        deferred = nil
        go(to: destination, lock: lock)
    }

    /// Qualquer site ou app pode montar um link destes: só passa o que tem a forma esperada.
    static func destination(for url: URL) -> Destination? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), schemes.contains(scheme),
              components.user == nil, components.password == nil, components.port == nil else { return nil }
        switch components.host?.lowercased() {
        case "biblioteca", "library": return .tab(.library)
        case "novidades", "updates": return .tab(.updates)
        case "historico", "history": return .tab(.history)
        case "explorar", "browse": return .tab(.browse)
        case "ajustes", "settings": return .tab(.settings)
        case "obra", "manga":
            guard let id = components.percentEncodedPath.dropFirst().removingPercentEncoding, isWorkId(id) else { return nil }
            return .work(id: id)
        default: return nil
        }
    }

    /// `com.lucadias.mangacademy` também é o retorno do login da conta (`://nexus`), que a
    /// sessão de autenticação trata sozinha; aqui esse host não leva a lugar nenhum.
    private static let schemes: Set<String> = ["mangacademy", "com.lucadias.mangacademy"]

    /// Ids de obra são `<fonte>:<endereço na fonte>` (ver `Manga.init`).
    static func isWorkId(_ id: String) -> Bool {
        guard id.utf8.count <= 1_024, let colon = id.firstIndex(of: ":") else { return false }
        let source = id[..<colon], remote = id[id.index(after: colon)...]
        guard (1...64).contains(source.count), !remote.isEmpty,
              source.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }),
              !id.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains) else { return false }
        return !remote.split(separator: "/").contains("..")
    }

    static func handle(_ item: UIApplicationShortcutItem) {
        switch item.type {
        case "updates": go(to: .tab(.updates))
        case "browse": go(to: .tab(.browse))
        default: go(to: .tab(.history))
        }
    }
}

/// O que o app usa do `CSSearchableIndex` (trocado nos testes).
protocol SpotlightIndexing {
    func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws
    func indexSearchableItems(_ items: [CSSearchableItem]) async throws
}

extension CSSearchableIndex: SpotlightIndexing {}

/// Põe as obras da biblioteca na busca do sistema. Com o conteúdo escondido (bloqueio ou
/// seletor de apps), tira tudo de lá: a busca mostra títulos sem pedir autenticação.
@MainActor
final class SpotlightLibrary {
    private let index: any SpotlightIndexing
    private var pending: Task<Void, Never>?

    init(index: any SpotlightIndexing) { self.index = index }

    @discardableResult
    func update(_ mangas: [Manga], hidden: Bool) -> Task<Void, Never> {
        let items = hidden ? [] : mangas.map { manga -> CSSearchableItem in
            let attributes = CSSearchableItemAttributeSet(contentType: .content)
            attributes.title = manga.title
            attributes.contentDescription = [manga.author, manga.desc].compactMap { $0 }.first
            attributes.keywords = manga.genres
            return CSSearchableItem(uniqueIdentifier: manga.id, domainIdentifier: AppLinks.spotlightDomain, attributeSet: attributes)
        }
        // Em fila: uma indexação em andamento não pode repor os itens depois da limpeza.
        let previous = pending
        let update = Task { [index] in
            await previous?.value
            try? await index.deleteSearchableItems(withDomainIdentifiers: [AppLinks.spotlightDomain])
            if !items.isEmpty { try? await index.indexSearchableItems(items) }
        }
        pending = update
        return update
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    private(set) var shield: PrivacyShield?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        shield = PrivacyShield(scene: windowScene)
        AppLock.shared.onUnlock = { AppLinks.openDeferred() }
    }

    func sceneWillResignActive(_ scene: UIScene) { AppLock.shared.willResignActive() }
    func sceneDidEnterBackground(_ scene: UIScene) { AppLock.shared.didEnterBackground() }
    func sceneWillEnterForeground(_ scene: UIScene) { AppLock.shared.willEnterForeground() }
    func sceneDidBecomeActive(_ scene: UIScene) { AppLock.shared.didBecomeActive() }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem) async -> Bool {
        await MainActor.run { AppLinks.handle(shortcutItem) }
        return true
    }
}
