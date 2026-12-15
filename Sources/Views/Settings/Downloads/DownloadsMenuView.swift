import SwiftUI

struct DownloadsMenuView: View {
    @State private var downloads = DownloadManager.shared

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    DownloadQueueView()
                } label: {
                    LabeledContent("Fila de downloads", value: downloads.queue.isEmpty ? "" : "\(downloads.queue.count)")
                }
                NavigationLink("Ajustes de download") { DownloadSettingsView() }
            }
            .listRowBackground(Theme.surface)
        }
        .themedList()
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .diagnosticScreen("downloads_menu")
    }
}
