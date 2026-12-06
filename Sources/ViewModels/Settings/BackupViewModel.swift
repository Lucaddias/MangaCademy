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
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Biblioteca.csv")
            try BackupManager.csv(context: context).write(to: url, atomically: true, encoding: .utf8)
            return url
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

    func refreshList() {
        automaticBackups = ((try? FileManager.default.contentsOfDirectory(at: BackupManager.backupsDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "mcbackup" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func load(_ url: URL) {
        let diagnostics = OperationalDiagnostics.shared
        let operation = diagnostics.begin("backup_import_read", screen: "backup")
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            if url.pathExtension.lowercased() == "tachibk" || url.pathExtension.lowercased() == "proto" {
                var backup = MihonBackupImporter.convert(try MihonBackupImporter.parse(data))
                backup.createdAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                pending = PendingRestore(backup: backup, source: "do Mihon")
            } else {
                pending = PendingRestore(backup: try BackupManager.decode(data), source: "do MangaCademy")
            }
            diagnostics.end(operation, .success)
        } catch {
            diagnostics.end(operation, .classify(error))
            message = "Não foi possível ler o arquivo: \(error.localizedDescription)"
        }
    }
}
