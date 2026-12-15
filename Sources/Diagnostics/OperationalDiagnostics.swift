import Foundation
import Observation
import UIKit

struct DiagnosticEvent: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case visit, control, operation, system, transition, stall
    }

    enum Result: String, Codable, Sendable {
        case success, empty, failure, abandoned, cancelled, offline, timeout, blocked, unavailable
    }

    var kind: Kind
    var screen: String?
    var name: String?
    var result: Result?
    var durationMs: Int?
    var exposed: Bool?
    var activations: Int?
    var count: Int?
}

@MainActor
@Observable
final class OperationalDiagnostics {
    static let shared = OperationalDiagnostics()

    struct Operation {
        fileprivate let generation: Int
        fileprivate let name: String
        fileprivate let screen: String?
        fileprivate let start: ContinuousClock.Instant
    }

    private struct Control {
        var exposedAtMs: Int?
        var firstActivationMs: Int?
        var activations = 0
    }

    private final class Visit {
        let screen: String
        let started: ContinuousClock.Instant
        var controls: [String: Control] = [:]

        init(screen: String, started: ContinuousClock.Instant) {
            self.screen = screen
            self.started = started
        }

        func elapsed(at now: ContinuousClock.Instant) -> Duration { started.duration(to: now) }
    }

    private struct Screen {
        let id: UUID
        let name: String
        let parent: UUID?
        var visit: Visit?
    }

    nonisolated static let consentDateKey = "operational_diagnostics_consent_date"
    nonisolated static let preferenceKey = "operational_diagnostics_enabled"
    private(set) var isEnabled: Bool
    private(set) var hasConsentChoice: Bool
    private(set) var activeScreenID: UUID?
    let canSend: Bool

    var shouldRequestConsent: Bool { canSend && !hasConsentChoice }
    private let store: DiagnosticTransport?
    private let defaults: UserDefaults
    private let now: () -> ContinuousClock.Instant
    private let eventObserver: ((DiagnosticEvent) -> Void)?
    @ObservationIgnored private var screens: [Screen] = []
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pending: [DiagnosticEvent] = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var transitionTask: Task<Void, Never>?
    @ObservationIgnored private var settledScreen: String?
    @ObservationIgnored private var visibilityRevision = 0
    @ObservationIgnored private var responsivenessTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        endpoint: URL? = DiagnosticTransport.configuredEndpoint(),
        now: @escaping () -> ContinuousClock.Instant = { .now },
        eventObserver: ((DiagnosticEvent) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.now = now
        self.eventObserver = eventObserver
        canSend = endpoint != nil
        let enabled = defaults.bool(forKey: Self.preferenceKey)
        isEnabled = enabled
        hasConsentChoice = defaults.object(forKey: Self.preferenceKey) != nil
        store = eventObserver == nil ? DiagnosticTransport(endpoint: endpoint, enabled: enabled) : nil
    }

    func setEnabled(_ enabled: Bool) {
        guard !hasConsentChoice || enabled != isEnabled else { return }
        defaults.set(enabled, forKey: Self.preferenceKey)
        hasConsentChoice = true
        guard enabled != isEnabled else { return }
        generation += 1
        defaults.set(enabled ? Date.now : nil, forKey: Self.consentDateKey)
        isEnabled = enabled
        saveTask?.cancel()
        saveTask = nil
        pending.removeAll()
        activeScreenID = nil
        for index in screens.indices { screens[index].visit = nil }
        resetNavigation()
        if enabled { resumeTop() }
        updateResponsivenessProbe()
        if eventObserver == nil { SystemDiagnostics.shared.update(enabled: enabled) }
        if let store {
            let generation = generation
            Task { await store.setEnabled(enabled, generation: generation) }
        }
    }

    func sceneActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            resumeTop()
            drain()
        } else {
            // Conclui a visita ao sair do primeiro plano para preservar amostras ao encerrar o app.
            closeTop()
            resetNavigation()
            drain()
        }
        updateResponsivenessProbe()
    }

    func show(_ name: StaticString, id: UUID, parent: UUID? = nil) {
        guard !screens.contains(where: { $0.id == id }) else { return }
        let screen = Screen(id: id, name: String(describing: name), parent: parent)
        if let child = screens.firstIndex(where: { $0.parent == id }) {
            screens.insert(screen, at: child)
            return
        }
        closeTop()
        screens.append(screen)
        resumeTop()
    }

    func hide(id: UUID) {
        guard let index = screens.firstIndex(where: { $0.id == id }) else { return }
        let wasTop = index == screens.count - 1
        if wasTop { closeTop() }
        screens.remove(at: index)
        if wasTop { resumeTop() }
    }

    func expose(_ id: StaticString, in screenID: UUID?) {
        guard isEnabled, isActive, let index = screens.indices.last, screens[index].id == screenID,
              let visit = screens[index].visit else { return }
        let name = String(describing: id)
        guard visit.controls[name]?.exposedAtMs == nil, visit.controls.count < 256 else { return }
        visit.controls[name, default: Control()].exposedAtMs = milliseconds(visit.elapsed(at: now()))
    }

    func activate(_ id: StaticString, in screenID: UUID? = nil) {
        guard isEnabled, isActive, let index = screens.indices.last,
              screenID == nil || screens[index].id == screenID, let visit = screens[index].visit else { return }
        let name = String(describing: id)
        guard var control = visit.controls[name] ?? (visit.controls.count < 256 ? Control() : nil) else { return }
        if control.activations == 0, let exposed = control.exposedAtMs {
            control.firstActivationMs = max(0, milliseconds(visit.elapsed(at: now())) - exposed)
        }
        control.activations += 1
        visit.controls[name] = control
    }

    func begin(_ name: StaticString, screen: StaticString? = nil) -> Operation? {
        guard isEnabled else { return nil }
        return Operation(generation: generation, name: String(describing: name),
                         screen: screen.map { String(describing: $0) } ?? screens.last?.name, start: now())
    }

    func end(_ operation: Operation?, _ result: DiagnosticEvent.Result) {
        guard let operation, isEnabled, operation.generation == generation else { return }
        record(DiagnosticEvent(kind: .operation, screen: operation.screen, name: operation.name,
                               result: result, durationMs: milliseconds(operation.start.duration(to: now()))))
    }

    func system(_ events: [DiagnosticEvent]) {
        guard isEnabled else { return }
        for event in events { record(event) }
    }

    func checkpoint() { drain() }

    func awaitNavigationSettlement() async {
        await transitionTask?.value
    }

    private func resumeTop() {
        guard isEnabled, isActive, let index = screens.indices.last, screens[index].visit == nil else { return }
        screens[index].visit = Visit(screen: screens[index].name, started: now())
        activeScreenID = screens[index].id
        visibilityRevision &+= 1
        scheduleTransition()
        if ["library", "updates", "history", "browse", "settings"].contains(screens[index].name) {
            for tab in AppNavigation.Tab.allCases { expose(tab.diagnosticControlID, in: screens[index].id) }
        }
    }

    private func closeTop() {
        guard let index = screens.indices.last, let visit = screens[index].visit else { return }
        screens[index].visit = nil
        activeScreenID = nil
        visibilityRevision &+= 1
        let elapsed = milliseconds(visit.elapsed(at: now()))
        guard elapsed > 0 || !visit.controls.isEmpty else { return }
        record(DiagnosticEvent(kind: .visit, screen: visit.screen, durationMs: elapsed))
        for (name, control) in visit.controls {
            record(DiagnosticEvent(kind: .control, screen: visit.screen, name: name,
                                   durationMs: control.firstActivationMs,
                                   exposed: control.exposedAtMs != nil, activations: control.activations))
        }
    }

    private func resetNavigation() {
        transitionTask?.cancel()
        transitionTask = nil
        settledScreen = nil
    }

    private func scheduleTransition() {
        transitionTask?.cancel()
        transitionTask = Task { [weak self] in
            // O SwiftUI pode ocultar e montar mais de um destino na mesma troca.
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, isEnabled, isActive,
                  let active = screens.last, active.id == activeScreenID else { return }
            transitionTask = nil
            if let previous = settledScreen, previous != active.name {
                record(DiagnosticEvent(kind: .transition, screen: previous, name: active.name))
            }
            settledScreen = active.name
        }
    }

    private func updateResponsivenessProbe() {
        guard isEnabled, isActive, eventObserver == nil else {
            responsivenessTask?.cancel()
            responsivenessTask = nil
            return
        }
        guard responsivenessTask == nil else { return }
        responsivenessTask = Task.detached(priority: .utility) { [weak self] in
            // Apenas uma chamada pendente na fila principal, mesmo durante um bloqueio longo.
            var revision: Int?
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                let queuedAt = ContinuousClock.Instant.now
                guard let self else { return }
                revision = await self.probeResponsiveness(queuedAt: queuedAt, previousRevision: revision)
            }
        }
    }

    private func probeResponsiveness(queuedAt: ContinuousClock.Instant, previousRevision: Int?) -> Int? {
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return nil }
        return recordResponsiveness(delay: queuedAt.duration(to: .now), previousRevision: previousRevision)
    }

    func recordResponsiveness(delay: Duration, previousRevision: Int?) -> Int? {
        guard isEnabled, isActive, let screen = screens.last, screen.id == activeScreenID else { return nil }
        if previousRevision == visibilityRevision, delay >= .seconds(1) {
            record(DiagnosticEvent(kind: .stall, screen: screen.name, durationMs: milliseconds(delay)))
        }
        return visibilityRevision
    }

    private func record(_ event: DiagnosticEvent) {
        eventObserver?(event)
        guard store != nil else { return }
        pending.append(event)
        if pending.count >= 100 {
            drain()
        } else if saveTask == nil {
            saveTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.drain()
            }
        }
    }

    private func drain() {
        saveTask?.cancel()
        saveTask = nil
        guard isEnabled, let store else { return }
        let events = pending
        let generation = generation
        pending.removeAll(keepingCapacity: true)
        Task { await store.enqueue(events, generation: generation) }
    }

    private func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return Int(min(max(0, parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000), 86_400_000))
    }
}
