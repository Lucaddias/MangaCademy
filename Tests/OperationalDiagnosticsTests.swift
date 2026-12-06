import Foundation
import Testing
@testable import MihonReader

@MainActor
struct OperationalDiagnosticsTests {
    @MainActor
    private final class Harness {
        let defaults: UserDefaults
        let domain = "operational-diagnostics-tests-\(UUID())"
        let endpoint: URL?
        var time = ContinuousClock.Instant.now
        var events: [DiagnosticEvent] = []
        lazy var diagnostics = makeDiagnostics()

        init(endpoint: URL? = nil) {
            self.endpoint = endpoint
            defaults = UserDefaults(suiteName: domain)!
        }

        deinit { defaults.removePersistentDomain(forName: domain) }

        func makeDiagnostics() -> OperationalDiagnostics {
            OperationalDiagnostics(
                defaults: defaults, endpoint: endpoint, now: { [unowned self] in time },
                eventObserver: { [unowned self] event in events.append(event) }
            )
        }

        func advance(_ duration: Duration) { time = time.advanced(by: duration) }
    }

    @Test func consentRequestIsOfferedOnlyWithCollectorAndBeforeAChoice() throws {
        let withoutCollector = Harness()
        #expect(!withoutCollector.diagnostics.shouldRequestConsent)

        let collector = try #require(URL(string: "https://example.invalid/diagnostics/v1/batches"))
        let harness = Harness(endpoint: collector)
        #expect(harness.diagnostics.shouldRequestConsent)
        #expect(!harness.diagnostics.isEnabled)

        harness.diagnostics.setEnabled(false)
        let reopened = harness.makeDiagnostics()
        #expect(!reopened.shouldRequestConsent)
        #expect(!reopened.isEnabled)
        #expect(reopened.begin("page_load") == nil)

        reopened.setEnabled(true)
        let afterEnabling = harness.makeDiagnostics()
        #expect(!afterEnabling.shouldRequestConsent)
        #expect(afterEnabling.isEnabled)
        #expect(afterEnabling.begin("page_load") != nil)

        afterEnabling.setEnabled(false)
        let afterRevoking = harness.makeDiagnostics()
        #expect(!afterRevoking.shouldRequestConsent)
        #expect(!afterRevoking.isEnabled)
    }

    @Test func visitExcludesBackgroundAndCoveredTime() {
        let harness = Harness()
        let diagnostics = harness.diagnostics
        let library = UUID()
        let detail = UUID()
        diagnostics.setEnabled(true)
        diagnostics.show("library", id: library)
        diagnostics.sceneActive(true)
        harness.advance(.seconds(3))
        diagnostics.show("work_detail", id: detail, parent: library)
        harness.advance(.seconds(2))
        diagnostics.sceneActive(false)
        harness.advance(.seconds(60))
        diagnostics.sceneActive(true)
        harness.advance(.seconds(1))
        diagnostics.hide(id: detail)
        harness.advance(.seconds(1))
        diagnostics.hide(id: library)

        #expect(harness.events.filter { $0.kind == .visit }.map(\.screen) == ["library", "work_detail", "work_detail", "library"])
        #expect(harness.events.filter { $0.kind == .visit }.map(\.durationMs) == [3000, 2000, 1000, 1000])
    }

    @Test func controlTimeStartsAtVisibilityAndNativeActionsHaveNoSyntheticExposure() throws {
        let harness = Harness()
        let diagnostics = harness.diagnostics
        let id = UUID()
        diagnostics.setEnabled(true)
        diagnostics.sceneActive(true)
        diagnostics.show("reader", id: id)
        harness.advance(.seconds(2))
        diagnostics.expose("visible", in: id)
        diagnostics.expose("never_used", in: id)
        diagnostics.expose("covered_screen", in: UUID())
        harness.advance(.milliseconds(850))
        diagnostics.activate("visible")
        diagnostics.activate("native_menu_item")
        harness.advance(.milliseconds(150))
        diagnostics.activate("visible")
        diagnostics.hide(id: id)

        let visible = try #require(harness.events.first { $0.name == "visible" })
        #expect(visible.durationMs == 850)
        #expect(visible.activations == 2)
        #expect(visible.exposed == true)
        let native = try #require(harness.events.first { $0.name == "native_menu_item" })
        #expect(native.exposed == false)
        #expect(native.durationMs == nil)
        #expect(harness.events.first { $0.name == "never_used" }?.activations == 0)
        #expect(harness.events.allSatisfy { $0.name != "covered_screen" })
    }

    @Test func disabledCollectionAndOldOperationsAreIgnored() {
        let harness = Harness()
        let diagnostics = harness.diagnostics
        let id = UUID()
        diagnostics.sceneActive(true)
        diagnostics.show("reader", id: id)
        diagnostics.activate("ignored")
        #expect(diagnostics.begin("ignored") == nil)
        diagnostics.setEnabled(true)
        let old = diagnostics.begin("old")
        diagnostics.setEnabled(false)
        diagnostics.setEnabled(true)
        diagnostics.end(old, .success)
        let active = diagnostics.begin("page_load")
        harness.advance(.milliseconds(23))
        diagnostics.end(active, .timeout)
        #expect(harness.events.map(\.name) == ["page_load"])
        #expect(harness.events.first?.result == .timeout)
        #expect(harness.events.first?.durationMs == 23)
    }

    @Test func coalescesNavigationAndBreaksItAcrossForegroundSessions() async throws {
        let harness = Harness()
        let diagnostics = harness.diagnostics
        let library = UUID()
        diagnostics.setEnabled(true)
        diagnostics.sceneActive(true)
        diagnostics.show("library", id: library)
        try await Task.sleep(for: .milliseconds(320))

        let transient = UUID()
        diagnostics.show("work_detail", id: transient, parent: library)
        diagnostics.hide(id: transient)
        diagnostics.show("reader", id: UUID(), parent: library)
        try await Task.sleep(for: .milliseconds(320))
        diagnostics.sceneActive(false)
        diagnostics.show("settings", id: UUID())
        diagnostics.sceneActive(true)
        try await Task.sleep(for: .milliseconds(320))

        #expect(harness.events.filter { $0.kind == .transition } == [
            DiagnosticEvent(kind: .transition, screen: "library", name: "reader")
        ])
    }

    @Test func stallRequiresStableForegroundScreenAndThreshold() {
        let harness = Harness()
        let diagnostics = harness.diagnostics
        let library = UUID()
        diagnostics.setEnabled(true)
        diagnostics.sceneActive(true)
        diagnostics.show("library", id: library)

        let first = diagnostics.recordResponsiveness(delay: .seconds(2), previousRevision: nil)
        _ = diagnostics.recordResponsiveness(delay: .milliseconds(999), previousRevision: first)
        let reader = UUID()
        diagnostics.show("reader", id: reader, parent: library)
        let second = diagnostics.recordResponsiveness(delay: .seconds(2), previousRevision: first)
        _ = diagnostics.recordResponsiveness(delay: .milliseconds(1234), previousRevision: second)
        diagnostics.sceneActive(false)
        _ = diagnostics.recordResponsiveness(delay: .seconds(2), previousRevision: second)

        #expect(harness.events.filter { $0.kind == .stall } == [
            DiagnosticEvent(kind: .stall, screen: "reader", durationMs: 1234)
        ])
    }

    @Test func queueSurvivesRestartAndOptOutPurgesIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("queue.json")
        let event = DiagnosticEvent(kind: .visit, screen: "reader", durationMs: 110)
        let first = DiagnosticTransport(endpoint: nil, file: file, enabled: true)
        await first.enqueue([event], generation: 0)
        let restarted = DiagnosticTransport(endpoint: nil, file: file, enabled: true)
        await restarted.enqueue([event], generation: 0)
        let batches = try JSONDecoder().decode([DiagnosticBatch].self, from: Data(contentsOf: file))
        #expect(batches.map(\.events) == [[event], [event]])
        #expect(batches[0].id != batches[1].id)
        await restarted.setEnabled(false, generation: 2)
        await restarted.enqueue([event], generation: 1)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
