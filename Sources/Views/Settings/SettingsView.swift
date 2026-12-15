import SwiftUI

public struct SettingsView: View {
    @State private var cacheCleared = false

    public init() {}

    public var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section { NavigationLink("Fontes") { SourceSettingsView() } }
                    Section { NavigationLink("Biblioteca") { LibrarySettingsView() } }
                    Section { NavigationLink("Leitor") { ReaderSettingsView() } }
                    Section { NavigationLink("Downloads") { DownloadsMenuView() } }
                    Section { NavigationLink("Dados") { DataSettingsView(cacheCleared: $cacheCleared) } }
                    Section { NavigationLink("Diagnósticos") { DiagnosticsSettingsView() } }
                    Section { NavigationLink("Sobre") { AboutSettingsView() } }
                }
                .listRowBackground(Theme.surface)
            }
            .listSectionSpacing(Theme.Space.m)
            .contentMargins(.horizontal, Theme.Space.margin, for: .scrollContent)
            .themedList()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { PrimaryNavigationTitle(title: "Ajustes") }
            .navigationDestination(for: SourceRoute.self) { route in
                if let source = SourceRouter.shared.getSource(id: route.id) {
                    SourceBrowseView(source: source)
                }
            }
            .navigationDestination(for: UnifiedWork.self) { work in
                MangaDetailView(work: work)
            }
            .diagnosticScreen("settings")
        }
    }
}
