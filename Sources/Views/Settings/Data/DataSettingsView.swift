import SwiftUI

struct DataSettingsView: View {
    @Binding var cacheCleared: Bool

    var body: some View {
        Form {
            Section {
                NavigationLink("Estatísticas") { StatsView() }
                #if NEXUS_INTEGRATION
                NavigationLink("Conta do catálogo") { CatalogConnectionSettingsView() }
                #endif
                NavigationLink("Backup e restauração") { BackupView() }
                NavigationLink("Aparência e segurança") { SecurityAppearanceView() }
                NavigationLink("Limpeza e avançado") { DataCleanupView() }
                Button {
                    OperationalDiagnostics.shared.activate("settings_clear_cache")
                    ImageCache.shared.clearCache()
                    MetadataCache.shared.clear()
                    cacheCleared = true
                } label: {
                    HStack {
                        Text("Limpar cache de imagens")
                            .foregroundStyle(Theme.critical)
                        Spacer()
                        if cacheCleared {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Theme.positive)
                        }
                    }
                }
                .diagnosticControl("settings_clear_cache")
            }
            .listRowBackground(Theme.surface)
        }
        .themedList()
        .navigationTitle("Dados")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .diagnosticScreen("data_settings")
    }
}
