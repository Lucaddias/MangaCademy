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
                Button("Criar backup") {
                    OperationalDiagnostics.shared.activate("backup_create")
                    model.createBackup(context: modelContext)
                }
                .diagnosticControl("backup_create")
                Button("Restaurar backup") {
                    OperationalDiagnostics.shared.activate("backup_import")
                    importing = true
                }
                .diagnosticControl("backup_import")
                .disabled(model.isReading)
            } footer: {
                Text("Restaurar mescla com o que já existe: fica o maior progresso de cada capítulo. Aceita backups do MangaCademy (.mcbackup) e do Mihon/Tachiyomi (.tachibk).")
            }

            Section {
                Picker("Backup automático", selection: diagnosticBinding($settings.intervalHours, "backup_interval_hours")) {
                    Text("Desligado").tag(0)
                    Text("A cada 6 horas").tag(6)
                    Text("A cada 12 horas").tag(12)
                    Text("Diário").tag(24)
                    Text("A cada 2 dias").tag(48)
                    Text("Semanal").tag(24 * 7)
                }
                .diagnosticControl("backup_interval_hours")
                Stepper("Manter \(settings.keepCount) backups", value: diagnosticBinding($settings.keepCount, "backup_keep_count"), in: 1...10)
                .diagnosticControl("backup_keep_count")
                if let last = settings.lastAutomatic {
                    LabeledContent("Último", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                ForEach(model.automaticBackups, id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) {
                        OperationalDiagnostics.shared.activate("backup_open_local")
                        Task { await model.load(url) }
                    }
                    .diagnosticControl("backup_open_local")
                    .swipeActions {
                        Button("Compartilhar", systemImage: "square.and.arrow.up") { model.share(url) }
                    }
                    .contextMenu {
                        Button("Compartilhar", systemImage: "square.and.arrow.up") { model.share(url) }
                    }
                }
            } header: {
                Text("Automático")
            } footer: {
                Text("Ficam guardados só no app, fora do app Arquivos e do iCloud. Para levar um para outro lugar, deslize para o lado e toque em Compartilhar.")
            }

            Section("Exportar") {
                Button("Lista da biblioteca (CSV)") {
                    OperationalDiagnostics.shared.activate("backup_export_csv")
                    model.exportCSV(context: modelContext)
                }
                .diagnosticControl("backup_export_csv")
            }
        }
        .themedList()
        .navigationTitle("Backup")
        .hidesTabBar()
        .onAppear(perform: model.refreshList)
        .sheet(item: $model.shareItem) { ShareSheet(items: [$0.url]) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { Task { await model.load(url) } }
        }
        .confirmationDialog("Restaurar backup?", isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }), titleVisibility: .visible, presenting: model.pending) { item in
            Button("Restaurar \(item.backup.mangas.count) obras") {
                OperationalDiagnostics.shared.activate("backup_confirm_restore")
                model.restore(item, context: modelContext)
            }
        } message: { item in
            Text("Backup \(item.source) de \(item.backup.createdAt.formatted(date: .abbreviated, time: .shortened)).")
        }
        .alert("Backup", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { OperationalDiagnostics.shared.activate("backup_acknowledge") }
        } message: {
            Text(model.message ?? "")
        }
        .overlay { if model.isReading { ProgressView() } }
        .diagnosticScreen("backup")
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
