import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class BackupViewModel {
    let settings = BackupSettings.shared
    var shareItem: ShareFile?
    var pending: PendingRestore?
    var message: String?
    private(set) var automaticBackups: [URL] = []
    private(set) var isReading = false

    struct ShareFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    struct PendingRestore: Identifiable {
        let id = UUID()
        let backup: AppBackup
        let source: String
    }

    func createBackup(context: ModelContext) {
        export { try BackupManager.writeBackupFile(context: context) }
    }

    func exportCSV(context: ModelContext) {
        export {
            try BackupManager.writeExport(Data(BackupManager.csv(context: context).utf8), name: "Biblioteca.csv")
        }
    }

    func restore(_ item: PendingRestore, context: ModelContext) {
        let summary = BackupManager.restore(item.backup, context: context)
        NotificationCenter.default.post(name: .downloadsChanged, object: nil)
        message = summary.text
    }

    private func export(_ make: () throws -> URL) {
        let diagnostics = OperationalDiagnostics.shared
        let operation = diagnostics.begin("backup_export", screen: "backup")
        do {
            shareItem = ShareFile(url: try make())
            diagnostics.end(operation, .success)
        } catch {
            diagnostics.end(operation, .classify(error))
            message = error.localizedDescription
        }
    }

    func share(_ url: URL) {
        shareItem = ShareFile(url: url)
    }

    func refreshList() {
        automaticBackups = ((try? FileManager.default.contentsOfDirectory(at: BackupManager.backupsDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "mcbackup" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private enum Loaded: Sendable {
        case app(AppBackup)
        case mihon(MihonBackupImporter.Backup, modifiedAt: Date?)
    }

    /// Lê e confere o arquivo fora da thread principal: ele pode ser grande, ou feito para travar o app.
    func load(_ url: URL) async {
        guard !isReading else { return }
        isReading = true
        defer { isReading = false }
        let diagnostics = OperationalDiagnostics.shared
        let operation = diagnostics.begin("backup_import_read", screen: "backup")
        do {
            let loaded = try await Task.detached(priority: .userInitiated) { () throws -> Loaded in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try BackupFile.read(url)
                guard ["tachibk", "proto"].contains(url.pathExtension.lowercased()) else { return .app(try BackupManager.decode(data)) }
                let modifiedAt = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                return .mihon(try MihonBackupImporter.parse(data), modifiedAt: modifiedAt)
            }.value
            switch loaded {
            case .app(let backup):
                pending = PendingRestore(backup: backup, source: "do MangaCademy")
            case .mihon(let parsed, let modifiedAt):
                var backup = MihonBackupImporter.convert(parsed)
                backup.createdAt = modifiedAt ?? Date()
                pending = PendingRestore(backup: backup, source: "do Mihon")
            }
            diagnostics.end(operation, .success)
        } catch {
            diagnostics.end(operation, .classify(error))
            message = "Não foi possível ler o arquivo: \(error.localizedDescription)"
        }
    }
}
