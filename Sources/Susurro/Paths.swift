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

    static var isDemo: Bool { ProcessInfo.processInfo.environment["SUSURRO_DEMO"] != nil }
}

extension StringProtocol {
    /// minúsculas y sin tildes, para buscar
    var folded: String { folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
