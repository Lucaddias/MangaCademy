import SwiftUI

struct DiagnosticsSettingsView: View {
    var body: some View {
        Form {
            OperationalDiagnosticsSettings()
                .listRowBackground(Theme.surface)
        }
        .themedList()
        .navigationTitle("Diagnósticos")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .diagnosticScreen("diagnostics_settings")
    }
}
