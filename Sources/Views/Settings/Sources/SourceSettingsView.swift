import SwiftUI

struct SourceSettingsView: View {
    @State private var router = SourceRouter.shared
    @AppStorage(Preferences.Key.languageFilter) private var filterRaw: String = Preferences.Default.languageFilter.rawValue

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    SourcesCatalogView()
                } label: {
                    LabeledContent("Catálogo de fontes") {
                        Text("\(router.totalSourceCount)")
                            .monospacedDigit()
                    }
                }
                .accessibilityValue("\(router.totalSourceCount) fontes integradas")

                NavigationLink("Fontes") {
                    SourcesListView()
                        .navigationTitle("Fontes")
                        .navigationBarTitleDisplayMode(.inline)
                }

                Picker("Idioma preferido", selection: diagnosticBinding($filterRaw, "settings_filter_raw")) {
                    ForEach(LanguageFilter.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .diagnosticControl("settings_filter_raw")
            }
            .listRowBackground(Theme.surface)

            Section {
                Button {
                    OperationalDiagnostics.shared.activate("settings_refresh_sources")
                    Task { await router.probeNativeSources() }
                } label: {
                    HStack {
                        Text("Verificar fontes nativas")
                        Spacer()
                        if router.isProbing {
                            ProgressView()
                        } else if let updated = router.lastHealthCheck {
                            Text(updated.formatted(.relative(presentation: .named)))
                                .foregroundStyle(Theme.inkTertiary)
                        }
                    }
                }
                .diagnosticControl("settings_refresh_sources")
                .disabled(router.isProbing)

                if router.unhealthySourceCount > 0 {
                    Button("Limpar falhas temporárias (\(router.unhealthySourceCount))") {
                        router.resetAllHealth()
                    }
                }
            }
            .listRowBackground(Theme.surface)
        }
        .themedList()
        .navigationTitle("Fontes")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .diagnosticScreen("source_settings")
    }
}
