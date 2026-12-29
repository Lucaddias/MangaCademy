import Foundation
import ImageIO

/// Limites de um arquivo de backup. Ele pode vir de qualquer lugar (outra pessoa, um site), então
/// um arquivo pequeno não pode fazer o app gastar memória sem fim.
enum BackupLimits {
    static let maxFileBytes = 64 << 20
    /// Com folga para bibliotecas grandes: ~250 bytes por capítulo no JSON.
    static let maxInflatedBytes = 256 << 20
    static let maxMangas = 20_000
    static let maxChapters = 1_000_000
    static let maxHistory = 1_000_000
    static let maxCategories = 1_000
    static let maxListItems = 1_000
    static let maxCoverBytes = 16 << 20
    static let maxCoverPixels = 100_000_000
    static let maxCount = 1_000_000
}

enum BackupError: LocalizedError, Equatable {
    case corrupted, tooLarge, tooManyItems

    var errorDescription: String? {
        switch self {
        case .corrupted: return "o arquivo está corrompido ou não é um backup."
        case .tooLarge: return "o arquivo é grande demais."
        case .tooManyItems: return "o arquivo tem mais itens do que um backup pode ter."
        }
    }
}

/// Lê o arquivo escolhido sem passar do limite, qualquer que seja o tamanho que ele declara.
enum BackupFile {
    static func read(_ url: URL, limit: Int = BackupLimits.maxFileBytes) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while data.count <= limit, let chunk = try handle.read(upToCount: min(1 << 20, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
        }
        guard data.count <= limit else { throw BackupError.tooLarge }
        return data
    }
}

// MARK: - Preferências

/// Preferências que entram no backup, uma a uma, com os valores que cada uma aceita. O que não
/// está aqui não é exportado nem restaurado: bloqueio do app (`security_*`), modo anônimo, domínio
/// das fontes e dados internos (`library_recent_*`).
enum BackupPreferences {
    enum Rule {
        case bool
        case int(ClosedRange<Int>)
        case double(ClosedRange<Double>)
        case string
        case strings

        func accepts(_ preference: BackupPreference) -> Bool {
            switch (self, preference) {
            case (.bool, .bool): return true
            case (.int(let range), .int(let value)): return range.contains(value)
            case (.double(let range), .double(let value)): return range.contains(value)
            // Um `Double` redondo (0.0) é lido do UserDefaults como inteiro.
            case (.double(let range), .int(let value)): return range.contains(Double(value))
            case (.string, .string(let value)): return value.utf8.count <= 512
            case (.strings, .strings(let values)):
                return values.count <= BackupLimits.maxListItems && values.allSatisfy { $0.utf8.count <= 512 }
            default: return false
            }
        }
    }

    static let rules: [String: Rule] = {
        var rules: [String: Rule] = [:]
        func add(_ rule: Rule, _ keys: String...) { for key in keys { rules[key] = rule } }
        // Leitor
        add(.bool, "default_reader_webtoon", "reader_volume_buttons", "reader_volume_buttons_inverted", "reader_crop_borders",
            "reader_show_page_number", "reader_keep_screen_on", "reader_dual_page", "reader_rotate_wide", "reader_grayscale",
            "reader_invert", "reader_color_filter", "reader_skip_read", "reader_skip_dupes", "reader_preload_wifi",
            "reader_always_transition", "reader_tap_zones_explained")
        add(.int(0...100), "reader_default_mode", "reader_orientation", "reader_preload_count")
        add(.double(0...100), "reader_webtoon_padding")
        add(.double(0...1), "reader_dimming")
        add(.string, "reader_tap_zones", "reader_tap_inversion", "reader_page_scale", "reader_zoom_start", "reader_background",
            "reader_color_filter_hex", "reader_color_filter_blend", "reader_data_saver")
        // Biblioteca
        add(.string, "library_display", "library_sort", "library_default_category", "library_selected_category")
        add(.int(0...20), "library_columns_portrait", "library_columns_landscape")
        add(.int(0...10), "library_filter_unread", "library_filter_started", "library_filter_completed",
            "library_filter_bookmarked", "library_filter_downloaded")
        add(.strings, "library_filter_tags")
        add(.bool, "library_sort_ascending", "library_badge_unread", "library_badge_download", "library_badge_language",
            "library_continue_button", "library_category_tabs")
        add(.int(Int.min...Int.max), "library_random_seed")
        // Capítulos
        add(.int(0...Int.max), "chapter_flags_default")
        add(.string, "chapter_swipe_start", "chapter_swipe_end")
        // Atualizações
        add(.int(0...24 * 365), "update_interval_hours")
        add(.bool, "update_only_wifi", "update_skip_completed", "update_skip_not_started", "update_skip_unread",
            "update_skip_prediction", "update_throttle_inactive", "update_refresh_metadata", "update_notify")
        add(.strings, "update_included_categories", "update_excluded_categories")
        // Downloads
        add(.bool, "download_only_wifi", "download_delete_after_read", "download_keep_bookmarked", "download_delete_on_remove",
            "download_new_chapters", "download_only_mode")
        add(.int(0...20), "download_parallel_sources", "download_parallel_pages")
        add(.int(0...100), "download_ahead")
        add(.strings, "download_new_categories")
        // Catálogo e aparência
        add(.string, "catalog_language_filter", "catalog_source", "catalog_last_source")
        add(.strings, "disabled_sources", "disabled_source_languages", "pinned_sources")
        add(.int(0...2), "appearance_theme")
        return rules
    }()

    static func accepts(_ key: String, _ preference: BackupPreference) -> Bool {
        rules[key]?.accepts(preference) == true
    }
}

// MARK: - Conteúdo

extension AppBackup {
    /// Recusa quantidades que nenhuma biblioteca real tem.
    func checkCounts() throws {
        guard mangas.count <= BackupLimits.maxMangas, categories.count <= BackupLimits.maxCategories,
              history.count <= BackupLimits.maxHistory else { throw BackupError.tooManyItems }
        var chapters = 0
        for manga in mangas {
            chapters += manga.chapters.count
            guard chapters <= BackupLimits.maxChapters, manga.genres.count <= BackupLimits.maxListItems,
                  manga.categoryIds.count <= BackupLimits.maxListItems,
                  manga.excludedScanlators.count <= BackupLimits.maxListItems else { throw BackupError.tooManyItems }
        }
    }
}

/// Traz os valores para faixas que o resto do app sabe mostrar. Sem isso, um número absurdo
/// restaurado derrubaria o app toda vez que a obra aparecesse.
extension AppBackup.BackupManga {
    func sanitized() -> Self {
        var copy = self
        copy.favoriteAt = favoriteAt.flatMap(BackupValue.date)
        // Endereço de arquivo faria o app abrir algo do próprio aparelho.
        if let coverUrl, URL(string: coverUrl)?.isFileURL == true { copy.coverUrl = nil }
        if let customCover, !BackupValue.isCover(customCover) { copy.customCover = nil }
        copy.chapters = chapters.map { $0.sanitized() }
        return copy
    }
}

extension AppBackup.BackupChapter {
    func sanitized() -> Self {
        var copy = self
        copy.chapterNumber = BackupValue.chapterNumber(chapterNumber)
        copy.orderIndex = BackupValue.count(orderIndex)
        copy.lastPageRead = BackupValue.count(lastPageRead)
        copy.totalPages = BackupValue.count(totalPages)
        copy.uploadDate = uploadDate.flatMap(BackupValue.date)
        copy.lastReadDate = lastReadDate.flatMap(BackupValue.date)
        copy.dateFetch = dateFetch.flatMap(BackupValue.date)
        return copy
    }
}

extension AppBackup.BackupHistory {
    /// `nil` quando a data de leitura não é válida (o histórico é ordenado por ela).
    func sanitized() -> Self? {
        guard let readAt = BackupValue.date(readAt) else { return nil }
        var copy = self
        copy.readAt = readAt
        copy.pageNumber = BackupValue.count(pageNumber)
        copy.totalPages = BackupValue.count(totalPages)
        copy.timeRead = timeRead.isFinite ? min(max(timeRead, 0), 1e9) : 0
        return copy
    }
}

enum BackupValue {
    static func count(_ value: Int) -> Int { min(max(value, 0), BackupLimits.maxCount) }

    static func count(_ value: Int64) -> Int { count(Int(clamping: value)) }

    /// -1 é "sem número".
    static func chapterNumber(_ value: Double) -> Double {
        value.isFinite && abs(value) <= Double(BackupLimits.maxCount) ? value : -1
    }

    /// De 1970 ao ano 2100.
    static func date(_ value: Date) -> Date? {
        (0...4_102_444_800).contains(value.timeIntervalSince1970) ? value : nil
    }

    static func isCover(_ data: Data) -> Bool {
        guard data.count <= BackupLimits.maxCoverBytes, ImageDiskStore.isImage(data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return false }
        return width <= BackupLimits.maxCoverPixels / height
    }
}
