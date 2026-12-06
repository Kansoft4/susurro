import AppKit

enum PrefKey {
    static let locale = "locale"
    static let engine = "engine"
    static let onboarded = "onboarded"
    static let dictionary = "dictionary"
    static let sounds = "sounds"
    static let correction = "correction"
    static let appearance = "appearance"
    static let idlePill = "idlePill"
    static let micMode = "micMode"
}

enum Correction: String, CaseIterable, Identifiable {
    case light, full
    var id: String { rawValue }
    var label: String {
        switch self {
        case .light: return "Ligera: puntuación y muletillas, tus mismas palabras"
        case .full: return "Completa: también pule, arregla palabras y hace listas"
        }
    }
}

enum Engine: String, CaseIterable, Identifiable {
    case local, apple, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .local: return "Integrada en Susurro"
        case .apple: return "Apple Intelligence"
        case .off: return "Sin IA (texto tal cual)"
        }
    }
}

enum Prefs {
    static let locales: [(id: String, name: String)] = [
        ("es-US", "Español (Latinoamérica)"),
        ("es-MX", "Español (México)"),
        ("es-ES", "Español (España)"),
        ("es-CL", "Español (Chile)"),
        ("en-US", "English (US)"),
    ]

    static func register() {
        let d = UserDefaults.standard
        if d.string(forKey: PrefKey.engine) == "ollama" { d.set(Engine.local.rawValue, forKey: PrefKey.engine) }
        d.removeObject(forKey: "ollamaModel")
        UserDefaults.standard.register(defaults: [
            PrefKey.locale: "es-US",
            PrefKey.engine: Engine.local.rawValue,
            PrefKey.onboarded: false,
            PrefKey.dictionary: "",
            PrefKey.sounds: true,
            PrefKey.correction: Correction.light.rawValue,
            PrefKey.appearance: "dark",
            PrefKey.idlePill: true,
            PrefKey.micMode: "auto",
        ])
    }

    static var locale: String { UserDefaults.standard.string(forKey: PrefKey.locale) ?? "es-US" }
    static var engine: Engine { Engine(rawValue: UserDefaults.standard.string(forKey: PrefKey.engine) ?? "") ?? .local }
    static var onboarded: Bool { UserDefaults.standard.bool(forKey: PrefKey.onboarded) }
    static var sounds: Bool { UserDefaults.standard.bool(forKey: PrefKey.sounds) }
    static var idlePill: Bool { UserDefaults.standard.bool(forKey: PrefKey.idlePill) }
    /// Oscuro por defecto. `SUSURRO_APPEARANCE` (light|dark|system) lo fuerza, útil para capturas.
    @MainActor static func applyAppearance() {
        let value = ProcessInfo.processInfo.environment["SUSURRO_APPEARANCE"]
            ?? UserDefaults.standard.string(forKey: PrefKey.appearance) ?? "dark"
        switch value {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "system": NSApp.appearance = nil
        default: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    static var correction: Correction {
        Correction(rawValue: UserDefaults.standard.string(forKey: PrefKey.correction) ?? "") ?? .light
    }

    /// Cada línea del diccionario es una palabra ("Next.js") o un reemplazo ("next yes -> Next.js").
    private static var dictionaryLines: [String] {
        (UserDefaults.standard.string(forKey: PrefKey.dictionary) ?? "")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static var replacements: [(from: String, to: String)] {
        dictionaryLines.compactMap { line in
            let parts = line.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            return (parts[0], parts[1])
        }
    }

    static var vocabulary: [String] {
        dictionaryLines.compactMap { $0.components(separatedBy: "->").last?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
