import Foundation
import SwiftData
import Testing
import UIKit
@testable import MihonReader

@MainActor
struct BackupSecurityTests {
    private func makeContext() throws -> ModelContext {
        let schema = ModelStore.schema
        return ModelContext(try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)))
    }

    private func isolatedDefaults() -> UserDefaults { UserDefaults(suiteName: "backup-\(UUID().uuidString)")! }

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Gzip

    private let text = Data(String(repeating: "MangaCademy ", count: 500).utf8)

    /// Cabeçalho com todos os campos opcionais, como outros programas podem gerar.
    private func gzip(flags: UInt8, optional: [UInt8], body: Data) -> Data {
        var header: [UInt8] = [0x1F, 0x8B, 8, flags, 0, 0, 0, 0, 0, 0xFF] + optional
        if flags & 0x02 != 0 {
            let crc = CRC32.checksum(header)
            header += [UInt8(crc & 0xFF), UInt8(crc >> 8 & 0xFF)]
        }
        return Data(header) + body
    }

    @Test func readsEveryOptionalHeaderField() throws {
        let body = try Gzip.compress(text).dropFirst(10)
        // 300 bytes de FEXTRA: o tamanho usa os dois bytes.
        let extra: [UInt8] = [0x2C, 0x01] + [UInt8](repeating: 7, count: 300)
        let name = Array("a.json".utf8) + [0]
        #expect(try Gzip.decompress(gzip(flags: 0x04, optional: extra, body: body)) == text)
        #expect(try Gzip.decompress(gzip(flags: 0x1E, optional: extra + name + name, body: body)) == text)
        // Fatia com índice inicial diferente de zero.
        let sliced = (Data([1, 2, 3]) + (try Gzip.compress(text))).dropFirst(3)
        #expect(try Gzip.decompress(sliced) == text)
    }

    @Test func rejectsDamagedFiles() throws {
        let good = try Gzip.compress(text)
        var cases: [Data] = []
        for index in [good.count - 1, good.count - 5, good.count / 2, 2] { // ISIZE, CRC, corpo, método
            var bad = good
            bad[index] ^= 0x55
            cases.append(bad)
        }
        cases.append(good.dropLast(4))
        cases.append(good.prefix(good.count / 2))
        cases.append(good + (try Gzip.compress(Data("segundo".utf8))))
        cases.append(good + Data([0, 0, 0]))
        cases.append(gzip(flags: 0x04, optional: [0xFF, 0xFF], body: good.dropFirst(10)))
        cases.append(gzip(flags: 0x08, optional: [], body: Data(repeating: 1, count: 40)))
        cases.append(gzip(flags: 0x20, optional: [], body: good.dropFirst(10)))
        for (index, data) in cases.enumerated() {
            #expect(throws: BackupError.corrupted, "caso \(index)") { try Gzip.decompress(data) }
        }
    }

    @Test func stopsDecompressionBombs() throws {
        let bomb = try Gzip.compress(Data(count: 40 << 20))
        #expect(bomb.count < 1 << 20)
        #expect(throws: BackupError.tooLarge) { try Gzip.decompress(bomb, limit: 1 << 20) }
        #expect(try Gzip.decompress(bomb).count == 40 << 20)
        #expect(try Gzip.decompress(try Gzip.compress(text), limit: text.count) == text)
        #expect(throws: BackupError.tooLarge) { try Gzip.decompress(try Gzip.compress(text), limit: text.count - 1) }
    }

    @Test func readsFilesOnlyUpToTheLimit() throws {
        let url = try temporaryFolder().appendingPathComponent("b.mcbackup")
        try Data(count: 3 << 20).write(to: url)
        #expect(try BackupFile.read(url, limit: 3 << 20).count == 3 << 20)
        #expect(throws: BackupError.tooLarge) { try BackupFile.read(url, limit: (3 << 20) - 1) }
    }

    @Test func exportDropsCoversInsteadOfWritingAnUnreadableFile() throws {
        var backup = AppBackup()
        var manga = try #require(forged().mangas.first)
        manga.customCover = Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
        backup.mangas = [manga]
        let light = try BackupManager.decode(BackupManager.encode(backup, fileLimit: 100_000))
        #expect(light.mangas.count == 1 && light.mangas[0].customCover == nil)
        #expect(try BackupManager.decode(BackupManager.encode(backup)).mangas[0].customCover == manga.customCover)
        #expect(throws: BackupError.tooLarge) { try BackupManager.encode(backup, fileLimit: 10) }
    }

    // MARK: - Protobuf

    @Test func protobufRejectsImpossibleLengths() {
        // Campo 1, bytes, comprimento 2^64-1 (antes derrubava o app) e comprimento maior que o arquivo.
        let huge = Data([0x0A] + [UInt8](repeating: 0xFF, count: 9) + [0x01])
        #expect(throws: BackupError.corrupted) { try MihonBackupImporter.parse(huge) }
        #expect(throws: BackupError.corrupted) { try MihonBackupImporter.parse(Data([0x0A, 0x7F, 0x00])) }
        #expect(throws: BackupError.corrupted) { try MihonBackupImporter.parse(Data([0x0B])) }
    }

    @Test func protobufLimitsHowManyItemsItCreates() {
        // Categorias vazias: 2 bytes cada.
        let many = Data((0...BackupLimits.maxCategories).flatMap { _ in [0x12, 0x00] as [UInt8] })
        #expect(throws: BackupError.tooManyItems) { try MihonBackupImporter.parse(many) }
    }

    @Test func mihonNumbersOutOfRangeDoNotTrap() {
        var manga = MihonBackupImporter.Manga()
        manga.url = "/m"
        var chapter = MihonBackupImporter.Chapter()
        chapter.lastPageRead = .max
        chapter.sourceOrder = .min
        chapter.chapterNumber = .infinity
        manga.chapters = [chapter]
        let converted = MihonBackupImporter.convert(MihonBackupImporter.Backup(mangas: [manga]))
        #expect(converted.mangas[0].chapters[0].chapterNumber == -1)
        #expect(converted.mangas[0].chapters[0].orderIndex == 0)
    }

    // MARK: - Restauração

    private func forged() -> AppBackup {
        let chapter = AppBackup.BackupChapter(
            remoteUrl: "/c", name: "c", chapterNumber: 1e300, uploadDate: Date(timeIntervalSince1970: 1e300), orderIndex: .max,
            isRead: false, isBookmarked: false, lastPageRead: .max, totalPages: .min
        )
        var backup = AppBackup()
        backup.mangas = [AppBackup.BackupManga(
            id: "s:/a", sourceId: "s", remoteUrl: "/a", title: "A", genres: [], status: 0, coverUrl: "file:///etc/passwd",
            isFavorite: true, categoryIds: [], chapterFlags: 0, excludedScanlators: [], notes: "",
            customCover: Data("não é imagem".utf8), chapters: [chapter]
        )]
        backup.history = [AppBackup.BackupHistory(
            mangaId: "s:/a", chapterId: "x", mangaTitle: "A", chapterName: "c", readAt: Date(timeIntervalSince1970: -1e300),
            pageNumber: 1, totalPages: 1, timeRead: 1
        )]
        return backup
    }

    @Test func forgedValuesAreClampedBeforeSaving() throws {
        let context = try makeContext()
        _ = BackupManager.restore(forged(), context: context, defaults: isolatedDefaults())
        let manga = try #require(try context.fetch(FetchDescriptor<Manga>()).first)
        #expect(manga.coverUrl == nil && manga.customCoverPath == nil)
        let chapter = try #require(ChapterStore.records(mangaId: manga.id, context: context).first)
        #expect(chapter.chapterNumber == -1)
        #expect(chapter.lastPageRead == BackupLimits.maxCount && chapter.totalPages == 0)
        #expect(chapter.uploadDate == nil)
        #expect(try context.fetchCount(FetchDescriptor<HistoryEntry>()) == 0)
    }

    @Test func keepsARealCustomCover() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 30)).image { $0.fill(CGRect(x: 0, y: 0, width: 20, height: 30)) }
        let jpeg = try #require(image.jpegData(compressionQuality: 0.8))
        #expect(BackupValue.isCover(jpeg))
        #expect(!BackupValue.isCover(Data("<html>".utf8)))
    }

    @Test func tooManyItemsAreRejected() {
        var backup = AppBackup()
        backup.categories = (0...BackupLimits.maxCategories).map { AppBackup.BackupCategory(id: "\($0)", name: "\($0)", order: $0) }
        #expect(throws: BackupError.tooManyItems) { try backup.checkCounts() }
    }

    @Test func backupCannotTouchSecurityOrInternalState() throws {
        let sensitive = ["security_lock", "security_lock_after", "security_hide_switcher", "incognito_mode",
                         "source_router_domain_overrides_v1", "library_recent_last_run", "library_recent_new_count", "onboarding_done"]
        var backup = AppBackup()
        for key in sensitive { backup.preferences[key] = .bool(false) }
        backup.preferences["reader_crop_borders"] = .bool(true)
        // Tipo ou faixa errados para uma chave válida.
        backup.preferences["library_columns_portrait"] = .int(-5)
        backup.preferences["reader_dimming"] = .double(50)
        backup.preferences["library_sort"] = .strings(["x"])

        let defaults = isolatedDefaults()
        defaults.set(true, forKey: "security_lock")
        _ = BackupManager.restore(backup, context: try makeContext(), defaults: defaults)
        #expect(defaults.bool(forKey: "security_lock"))
        #expect(defaults.object(forKey: "security_hide_switcher") == nil)
        #expect(defaults.object(forKey: "incognito_mode") == nil)
        #expect(defaults.object(forKey: "source_router_domain_overrides_v1") == nil)
        #expect(defaults.bool(forKey: "reader_crop_borders"))
        #expect(defaults.object(forKey: "library_columns_portrait") == nil)
        #expect(defaults.object(forKey: "reader_dimming") == nil)
        #expect(defaults.object(forKey: "library_sort") == nil)

        let exported = BackupManager.makeBackup(context: try makeContext(), defaults: defaults)
        #expect(Set(exported.preferences.keys) == ["reader_crop_borders"])
    }

    /// Todo ajuste do leitor precisa estar na lista, senão sai do backup sem ninguém notar.
    @Test func readerSettingsSurviveTheRoundTrip() throws {
        let defaults = isolatedDefaults()
        let settings = ReaderSettings(defaults: defaults)
        settings.defaultMode = .webtoon; settings.tapZones = .lShaped; settings.tapInversion = .none; settings.pageScale = .fitScreen
        settings.zoomStart = .automatic; settings.cropBorders = true; settings.webtoonSidePadding = 10; settings.background = .black
        settings.showPageNumber = false; settings.keepScreenOn = false; settings.defaultOrientation = .free
        settings.dualPageInLandscape = false; settings.rotateWidePages = true; settings.dimming = 0.5; settings.grayscale = true
        settings.invertColors = true; settings.colorFilterEnabled = true; settings.colorFilterHex = "#112233"
        settings.colorFilterBlend = .multiply; settings.skipRead = true; settings.skipDuplicates = true; settings.preloadCount = 8
        settings.preloadOnlyOnWifi = true; settings.dataSaver = .on; settings.alwaysShowTransition = true; settings.tapZonesExplained = true
        let library = LibraryPreferencesProbe.keys(in: defaults)
        let exported = BackupManager.makeBackup(context: try makeContext(), defaults: defaults).preferences
        #expect(library.subtracting(exported.keys).isEmpty)
        #expect(exported.count >= 26)
    }

    private enum LibraryPreferencesProbe {
        static func keys(in defaults: UserDefaults) -> Set<String> {
            Set(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("reader_") })
        }
    }

    // MARK: - Pastas

    @Test func automaticBackupsLiveInAPrivateFolder() throws {
        let path = BackupManager.backupsDirectory.path
        #expect(path.contains("/Library/Application Support/"))
        #expect(!path.contains("/Documents/"))
        let values = try URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func oldBackupsMoveOutOfDocuments() throws {
        let old = try temporaryFolder(), new = try temporaryFolder()
        try Data("1".utf8).write(to: old.appendingPathComponent("a.mcbackup"))
        try Data("2".utf8).write(to: old.appendingPathComponent("b.mcbackup"))
        try Data("já existe".utf8).write(to: new.appendingPathComponent("b.mcbackup"))
        try Data("do usuário".utf8).write(to: old.appendingPathComponent("leia.txt"))
        BackupManager.moveBackups(from: old, to: new)
        let fm = FileManager.default
        #expect(try fm.contentsOfDirectory(atPath: old.path) == ["leia.txt"])
        #expect(try fm.contentsOfDirectory(atPath: new.path).count == 3)
        #expect(try Data(contentsOf: new.appendingPathComponent("a.mcbackup")) == Data("1".utf8))
        #expect(try Data(contentsOf: new.appendingPathComponent("b.mcbackup")) == Data("já existe".utf8))
        try fm.removeItem(at: old.appendingPathComponent("leia.txt"))
        BackupManager.moveBackups(from: old, to: new)
        #expect(!fm.fileExists(atPath: old.path))
    }

    @Test func exportsReplaceThePreviousOne() throws {
        let first = try BackupManager.writeExport(Data("1".utf8), name: "a.mcbackup")
        let second = try BackupManager.writeExport(Data("2".utf8), name: "b.csv")
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(try Data(contentsOf: second) == Data("2".utf8))
        BackupManager.clearExports()
        #expect(!FileManager.default.fileExists(atPath: second.path))
    }

    @Test func viewModelReadsFilesAndReportsBadOnes() async throws {
        let folder = try temporaryFolder()
        let good = folder.appendingPathComponent("bom.mcbackup"), bad = folder.appendingPathComponent("ruim.mcbackup")
        try BackupManager.encode(forged()).write(to: good)
        try Data([0x1F, 0x8B] + [UInt8](repeating: 9, count: 60)).write(to: bad)
        let model = BackupViewModel()
        await model.load(good)
        #expect(model.pending?.backup.mangas.count == 1)
        #expect(model.message == nil && !model.isReading)
        model.pending = nil
        await model.load(bad)
        #expect(model.pending == nil)
        #expect(model.message?.contains("corrompido") == true)
    }
}
