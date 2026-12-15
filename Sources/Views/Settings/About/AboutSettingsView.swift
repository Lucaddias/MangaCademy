import SwiftUI

struct AboutSettingsView: View {
    @State private var router = SourceRouter.shared

    /// "1.0.0 (1)", lido do Info.plist do app.
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Versão", value: appVersion)
                LabeledContent("Roteador de fontes", value: "Catálogo próprio (\(router.totalSourceCount))")
            }
            .listRowBackground(Theme.surface)
        }
        .themedList()
        .navigationTitle("Sobre")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .diagnosticScreen("about_settings")
    }
}
