import SwiftUI

struct ReaderSettingsView: View {
    @State private var readerSettings = ReaderSettings.shared
    @AppStorage(Preferences.Key.readerVolumeButtons) private var volumeButtons = Preferences.Default.readerVolumeButtons
    @AppStorage(Preferences.Key.readerInvertVolumeButtons) private var invertVolumeButtons = Preferences.Default.readerInvertVolumeButtons

    var body: some View {
        Form {
            Section {
                Picker("Modo de leitura padrão", selection: diagnosticBinding($readerSettings.defaultMode, "settings_default_mode")) {
                    ForEach(ReadingMode.allCases) { Text($0.title).tag($0) }
                }
                .diagnosticControl("settings_default_mode")
                Toggle("Virar página com o volume", isOn: diagnosticBinding($volumeButtons, "settings_volume_buttons"))
                .diagnosticControl("settings_volume_buttons")
                Toggle("Inverter botões de volume", isOn: diagnosticBinding($invertVolumeButtons, "settings_invert_volume_buttons"))
                .diagnosticControl("settings_invert_volume_buttons")
                .disabled(!volumeButtons)
            }
            .listRowBackground(Theme.surface)
        }
        .themedList()
        .navigationTitle("Leitor")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .diagnosticScreen("settings_reader")
    }
}
