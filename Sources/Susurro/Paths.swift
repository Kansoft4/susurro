import Foundation

/// Dónde guarda Susurro sus datos: ~/Library/Application Support/Susurro (no pide permisos de carpetas).
/// `SUSURRO_DATA_DIR` permite usar otra carpeta (por ejemplo, datos de demostración).
enum Paths {
    static var support: URL {
        let dir: URL
        if let custom = ProcessInfo.processInfo.environment["SUSURRO_DATA_DIR"], !custom.isEmpty {
            dir = URL(fileURLWithPath: custom)
        } else {
            dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "Susurro")
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var meetings: URL {
        let dir = support.appending(path: "Reuniones")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var history: URL { support.appending(path: "historial.json") }

    /// Los modelos se pueden volver a bajar: fuera de Time Machine (pesan GB).
    static var models: URL {
        var dir = support.appending(path: "Modelos")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Se lee antes de escribir: esta ruta se pide seguido y la marca basta ponerla una vez.
        if (try? dir.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    /// Una copia que no es para quedarse: la que macOS traslada a una carpeta temporal (AppTranslocation) o la
    /// de un disco de solo lectura (el DMG). Un disco externo con tus apps (/Volumes/SSD/Applications) no cuenta.
    static func isTemporaryPlace(_ path: String) -> Bool {
        if path.contains("/AppTranslocation/") { return true }
        guard path.hasPrefix("/Volumes/") else { return false }
        return (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
    }

    static var isDemo: Bool { ProcessInfo.processInfo.environment["SUSURRO_DEMO"] != nil }
}

extension StringProtocol {
    /// minúsculas y sin tildes, para buscar
    var folded: String { folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
