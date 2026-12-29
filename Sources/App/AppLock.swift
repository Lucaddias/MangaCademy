import LocalAuthentication
import SwiftUI
import UIKit

/// Estado do bloqueio do app. Os eventos vêm da cena (`SceneDelegate`), na ordem em que o iOS
/// os entrega, para a tela já estar coberta quando ele tira a foto do seletor de apps.
@MainActor
@Observable
final class AppLock {
    static let shared = AppLock()

    struct Protection: Equatable {
        var lockEnabled = false
        var lockAfterMinutes = 0
        var hideInSwitcher = false

        /// O conteúdo não pode aparecer fora do app (seletor de apps, busca do sistema).
        var hidesContent: Bool { lockEnabled || hideInSwitcher }
    }

    private(set) var locked: Bool
    /// App fora do primeiro plano com o conteúdo escondido (sem pedir autenticação).
    private(set) var covered = false
    var shieldVisible: Bool { locked || covered }

    /// Chamados na hora, sem esperar o ciclo do SwiftUI.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onUnlock: (() -> Void)?

    @ObservationIgnored private let protection: @MainActor () -> Protection
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let evaluate: (@escaping @MainActor (Bool) -> Void) -> Void
    /// Relógio que anda com o aparelho dormindo e não muda com o ajuste de data.
    @ObservationIgnored private var leftAt: ContinuousClock.Instant?
    @ObservationIgnored private var authenticating = false
    /// Pede a autenticação sozinho uma vez por volta ao app; depois de cancelar, só pelo botão.
    @ObservationIgnored private var shouldPrompt = true

    init(
        protection: @escaping @MainActor () -> Protection = { AppSettings.shared.protection },
        now: @escaping () -> ContinuousClock.Instant = { .now },
        evaluate: @escaping (@escaping @MainActor (Bool) -> Void) -> Void = AppLock.systemAuthentication
    ) {
        self.protection = protection
        self.now = now
        self.evaluate = evaluate
        locked = protection().lockEnabled
    }

    func willResignActive() {
        covered = protection().hidesContent
        onChange?()
    }

    func didEnterBackground() {
        let protection = protection()
        covered = protection.hidesContent
        if leftAt == nil { leftAt = now() }
        if protection.lockEnabled, protection.lockAfterMinutes <= 0 { locked = true }
        shouldPrompt = true
        onChange?()
    }

    /// Antes de links e atalhos serem entregues: quem chega com o prazo vencido já encontra bloqueado.
    func willEnterForeground() {
        lockIfExpired()
        onChange?()
    }

    func didBecomeActive() {
        lockIfExpired()
        leftAt = nil
        covered = false
        onChange?()
        if locked, shouldPrompt { authenticate() }
    }

    func authenticate() {
        guard locked, !authenticating else { return }
        authenticating = true
        shouldPrompt = false
        evaluate { [weak self] success in
            guard let self else { return }
            authenticating = false
            guard success else { return }
            locked = false
            onChange?()
            onUnlock?()
        }
    }

    private func lockIfExpired() {
        let protection = protection()
        guard protection.lockEnabled, let leftAt else { return }
        if leftAt.duration(to: now()) >= .seconds(protection.lockAfterMinutes * 60) { locked = true }
    }

    nonisolated static func systemAuthentication(_ completion: @escaping @MainActor (Bool) -> Void) {
        LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Desbloquear o MangaCademy") { success, _ in
            Task { @MainActor in completion(success) }
        }
    }
}

/// Janela acima de todas as outras. Um `overlay` na tela raiz não cobre o leitor nem as folhas,
/// que são apresentados por cima dela.
@MainActor
final class PrivacyShield {
    let window: UIWindow
    private let lock: AppLock

    init(scene: UIWindowScene, lock: AppLock = .shared) {
        self.lock = lock
        window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        // Opaca por si só: cobre mesmo antes de o SwiftUI desenhar o conteúdo.
        window.backgroundColor = .systemBackground
        let host = UIHostingController(rootView: PrivacyShieldView(lock: lock))
        window.rootViewController = host
        lock.onChange = { [weak self] in self?.update() }
        update()
    }

    private func update() {
        let visible = lock.shieldVisible
        if visible {
            window.overrideUserInterfaceStyle = AppSettings.shared.interfaceStyle
            if lock.locked { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        }
        window.isHidden = !visible
        // Cobrir não basta: o VoiceOver ainda leria o que está por baixo.
        for other in window.windowScene?.windows ?? [] where other !== window {
            other.accessibilityElementsHidden = visible
        }
        if visible { window.layoutIfNeeded() }
    }
}

private struct PrivacyShieldView: View {
    let lock: AppLock

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.largeTitle)
                .accessibilityHidden(true)
            if lock.locked {
                Text("MangaCademy está bloqueado").font(.headline)
                Button("Desbloquear") {
                    OperationalDiagnostics.shared.activate("unlock_app")
                    lock.authenticate()
                }
                .buttonStyle(.borderedProminent)
                .diagnosticControl("unlock_app")
                .diagnosticScreen("app_locked")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}
