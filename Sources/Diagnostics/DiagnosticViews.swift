import SwiftUI
import UIKit

private struct DiagnosticReaderOpeningKey: EnvironmentKey {
    static let defaultValue: OperationalDiagnostics.Operation? = nil
}

private struct DiagnosticScreenKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    var diagnosticReaderOpening: OperationalDiagnostics.Operation? {
        get { self[DiagnosticReaderOpeningKey.self] }
        set { self[DiagnosticReaderOpeningKey.self] = newValue }
    }

    var diagnosticScreenID: UUID? {
        get { self[DiagnosticScreenKey.self] }
        set { self[DiagnosticScreenKey.self] = newValue }
    }
}

private struct DiagnosticScreenModifier: ViewModifier {
    let name: StaticString
    @State private var id = UUID()
    @Environment(\.diagnosticScreenID) private var parentID

    func body(content: Content) -> some View {
        content
            .environment(\.diagnosticScreenID, id)
            .onAppear { OperationalDiagnostics.shared.show(name, id: id, parent: parentID) }
            .onDisappear { OperationalDiagnostics.shared.hide(id: id) }
    }
}

private struct DiagnosticControlModifier: ViewModifier {
    let name: StaticString
    @Environment(\.diagnosticScreenID) private var screenID
    @Environment(\.isEnabled) private var isEnabled
    private final class Visibility { var visible = false }
    @State private var visibility = Visibility()

    func body(content: Content) -> some View {
        if OperationalDiagnostics.shared.isEnabled {
            let active = OperationalDiagnostics.shared.activeScreenID
            content
                .onDiagnosticVisibility { visible in
                    visibility.visible = visible
                    if visible { expose() }
                }
                .onChange(of: active) { _, _ in if visibility.visible { expose() } }
                .onChange(of: isEnabled) { _, _ in if visibility.visible { expose() } }
                .onDisappear { visibility.visible = false }
        } else {
            content
        }
    }

    private func expose() {
        guard isEnabled else { return }
        OperationalDiagnostics.shared.expose(name, in: screenID)
    }
}

extension View {
    func diagnosticScreen(_ name: StaticString) -> some View {
        modifier(DiagnosticScreenModifier(name: name))
    }

    func diagnosticControl(_ name: StaticString) -> some View {
        modifier(DiagnosticControlModifier(name: name))
    }

    func onDiagnosticVisibility(_ action: @escaping (Bool) -> Void) -> some View {
        let windowBounds = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds }.first ?? .null
        return onGeometryChange(for: Bool.self) { proxy in
            let frame = proxy.frame(in: .global)
            let visible = frame.intersection(windowBounds.isNull ? frame : windowBounds)
            guard visible.width > 0, visible.height > 0 else { return false }
            if #available(iOS 18, *), let bounds = proxy.bounds(of: .scrollView) {
                let clipped = proxy.frame(in: .scrollView).intersection(CGRect(origin: .zero, size: bounds.size))
                return clipped.width > 0 && clipped.height > 0
            }
            return true
        } action: { visible in
            action(visible)
        }
    }
}

struct OperationalDiagnosticsSettings: View {
    @State private var diagnostics = OperationalDiagnostics.shared

    var body: some View {
        Section {
            Toggle("Compartilhar diagnósticos de uso", isOn: Binding(
                get: { diagnostics.isEnabled },
                set: { diagnostics.setEnabled($0) }
            ))
            .disabled(!diagnostics.canSend && !diagnostics.isEnabled)
        } footer: {
            if diagnostics.canSend {
                Text("Envia tempos de carregamento, uso de controles e falhas para melhorar o funcionamento do app. Nenhum nome, conta, busca ou título lido é enviado.")
            } else {
                Text("O servidor de diagnósticos ainda não foi configurado nesta versão.")
            }
        }
    }
}

@MainActor
func diagnosticAction(_ name: StaticString, _ action: @escaping () -> Void) -> () -> Void {
    {
        OperationalDiagnostics.shared.activate(name)
        action()
    }
}

struct DiagnosticLinkArrival: ViewModifier {
    let action: (() -> Void)?
    @State private var arrived = false

    func body(content: Content) -> some View {
        content.onAppear {
            guard !arrived else { return }
            arrived = true
            action?()
        }
    }
}

@MainActor
func diagnosticBinding<Value: Equatable>(_ binding: Binding<Value>, _ name: StaticString) -> Binding<Value> {
    Binding(
        get: { binding.wrappedValue },
        set: { value, transaction in
            if value != binding.wrappedValue { OperationalDiagnostics.shared.activate(name) }
            binding.transaction(transaction).wrappedValue = value
        }
    )
}
