import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Criar, restaurar e importar backups (do app ou do Mihon), e exportar a biblioteca em CSV.
struct BackupView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var model = BackupViewModel()
    @State private var importing = false

    var body: some View {
        @Bindable var model = model
        @Bindable var settings = model.settings
        Form {
            Section {
                Button("Criar backup") { model.createBackup(context: modelContext) }
                Button("Restaurar backup") { importing = true }
            } footer: {
                Text("Restaurar mescla com o que já existe: fica o maior progresso de cada capítulo. Aceita backups do MangaCademy (.mcbackup) e do Mihon/Tachiyomi (.tachibk).")
            }

            Section {
                Picker("Backup automático", selection: $settings.intervalHours) {
                    Text("Desligado").tag(0)
                    Text("A cada 6 horas").tag(6)
                    Text("A cada 12 horas").tag(12)
                    Text("Diário").tag(24)
                    Text("A cada 2 dias").tag(48)
                    Text("Semanal").tag(24 * 7)
                }
                Stepper("Manter \(settings.keepCount) backups", value: $settings.keepCount, in: 1...10)
                if let last = settings.lastAutomatic {
                    LabeledContent("Último", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                ForEach(model.automaticBackups, id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) { model.load(url) }
                }
            } header: {
                Text("Automático")
            } footer: {
                Text("Salvos em Arquivos › No meu iPhone › MangaCademy › Backups.")
            }

            Section("Exportar") {
                Button("Lista da biblioteca (CSV)") {
                    model.exportCSV(context: modelContext)
                }
            }
        }
        .themedList()
        .navigationTitle("Backup")
        .onAppear(perform: model.refreshList)
        .sheet(item: $model.shareItem) { ShareSheet(items: [$0.url]) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { model.load(url) }
        }
        .confirmationDialog("Restaurar backup?", isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }), titleVisibility: .visible, presenting: model.pending) { item in
            Button("Restaurar \(item.backup.mangas.count) obras") {
                model.restore(item, context: modelContext)
            }
        } message: { item in
            Text("Backup \(item.source) de \(item.backup.createdAt.formatted(date: .abbreviated, time: .shortened)).")
        }
        .alert("Backup", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.message ?? "")
        }
    }

}

/// Folha de compartilhamento do sistema.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
