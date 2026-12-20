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
    static let pillX = "pillX"   // dónde dejaste la píldora: su centro, como fracción del ancho de la pantalla
    static let pillY = "pillY"   // y su borde de abajo, en puntos sobre el fondo de la pantalla
    static let micMode = "micMode"
    static let localModel = "localModel"
    static let customModel = "customModel"
    static let unloadAfter = "unloadAfter"
    // La IA en uso (servidor o API). Solo «Usar esta IA» la cambia: mirar otro servicio no cambia adónde van tus dictados.
    static let remotePreset = "remotePreset"
    static let remoteURL = "remoteURL"
    static let remoteModel = "remoteModel"
    // Lo que se edita en «Servidor o API» (el borrador), aparte de la IA en uso.
    static let remoteDraftPreset = "remoteDraftPreset"
    static let remoteDraftURL = "remoteDraftURL"
    static let remoteDraftModel = "remoteDraftModel"
    static let remoteCloudOK = "remoteCloudOK"   // el permiso viejo (para todos los servicios): solo se migra
    static let remoteCloudHost = "remoteCloudHost" // el servicio en la nube al que aceptaste enviar tus dictados
    static let showAdvanced = "showAdvanced"
    static let ownAI = "ownAI"           // gguf | remote | apple: la última "tu IA" que usaste
    static let lastEngine = "lastEngine" // para volver a encender la IA como estaba
    static let learnCorrections = "learnCorrections"
    static let dictionarySuggestions = "dictionarySuggestions"
    static let dictionaryIgnored = "dictionaryIgnored"
    static let collectMetrics = "collectMetrics"
    static let checkUpdates = "checkUpdates"     // buscar versiones nuevas cada 3 h
    static let updateLastCheck = "updateLastCheck"
    static let updateNotified = "updateNotified" // la última versión que ya se avisó con notificación
    static let updatedFrom = "updatedFrom"       // se actualizó sola desde esta versión (para avisar al reabrir)
    // Guía de inicio: solo lo que no se puede leer del sistema (los permisos se leen cada vez, porque cambian
    // fuera de la app). Con esto, si sales a mitad, la guía vuelve al primer paso que falta.
    static let guideAIDecided = "guideAIDecided"   // pulsaste «Descargar» o «Ahora no»
    static let guideTried = "guideTried"           // primer dictado hecho (o «Terminar sin probar»)
}

enum Correction: String, CaseIterable, Identifiable {
    case light, full
    var id: String { rawValue }
    var label: String {
        switch self {
        case .light: return "Mínima: puntuación y muletillas, tus mismas palabras"
        case .full: return "Completa: también pule, arregla palabras y hace listas"
        }
    }
}

enum Engine: String, CaseIterable, Identifiable {
    // "remote" y no "ollama": ese valor viejo se migra a .local en Prefs.register().
    case local, remote, apple, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .local: return "Integrada en Susurro"
        case .remote: return "Tu propia IA (servidor o API)"
        case .apple: return "Apple Intelligence"
        case .off: return "Sin IA (texto tal cual)"
        }
    }

    /// Los motores que se pueden elegir en este Mac (Apple Intelligence solo existe desde macOS 26).
    static var available: [Engine] {
        if #available(macOS 26, *) { return allCases }
        return allCases.filter { $0 != .apple }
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
        // Primera vez: la variante de español de tu región (el Dictado de macOS 14/15 la suele tener ya
        // descargada). Nunca inglés: la app es en español. A quien ya terminó la guía no se le cambia nada.
        if d.object(forKey: PrefKey.locale) == nil, !d.bool(forKey: PrefKey.onboarded) {
            let region = Locale.current.region?.identifier ?? ""
            if ["MX", "ES", "CL"].contains(region) { d.set("es-\(region)", forKey: PrefKey.locale) }
        }
        // Antes se aceptaba la nube con un sí general (remoteCloudOK); ahora va por servicio. Quien ya la había
        // aceptado sigue con el mismo servicio sin volver a ver el aviso.
        if d.bool(forKey: PrefKey.remoteCloudOK), d.string(forKey: PrefKey.remoteCloudHost) == nil,
           let host = RemoteLLM.normalized(d.string(forKey: PrefKey.remoteURL) ?? "")?.host {
            d.set(host, forKey: PrefKey.remoteCloudHost)
        }
        UserDefaults.standard.register(defaults: [
            PrefKey.locale: "es-US",
            PrefKey.engine: Engine.local.rawValue,
            PrefKey.onboarded: false,
            PrefKey.dictionary: "",
            PrefKey.sounds: true,
            PrefKey.correction: Correction.light.rawValue,
            PrefKey.appearance: "light",
            PrefKey.idlePill: true,
            PrefKey.micMode: "auto",
            PrefKey.localModel: "medio",
            PrefKey.unloadAfter: 0,
            PrefKey.remotePreset: "ollama",
            PrefKey.remoteURL: "http://localhost:11434/v1",
            PrefKey.remoteModel: "",
            PrefKey.showAdvanced: false,
            PrefKey.ownAI: "",
            PrefKey.lastEngine: Engine.local.rawValue,
            PrefKey.learnCorrections: true,
            PrefKey.collectMetrics: false,
            PrefKey.checkUpdates: true,
        ])
    }

    static var locale: String { UserDefaults.standard.string(forKey: PrefKey.locale) ?? "es-US" }
    /// Solo para pruebas por línea de comandos (`--cleantest … --model`).
    nonisolated(unsafe) static var engineOverride: Engine?
    static var engine: Engine {
        if let o = engineOverride { return o }
        let e = Engine(rawValue: UserDefaults.standard.string(forKey: PrefKey.engine) ?? "") ?? .local
        return Engine.available.contains(e) ? e : .local
    }
    /// Minutos sin usar la IA antes de liberar su memoria (0 = nunca).
    static var unloadAfter: Int { UserDefaults.standard.integer(forKey: PrefKey.unloadAfter) }
    static var onboarded: Bool { UserDefaults.standard.bool(forKey: PrefKey.onboarded) }
    static var sounds: Bool { UserDefaults.standard.bool(forKey: PrefKey.sounds) }
    static var idlePill: Bool { UserDefaults.standard.bool(forKey: PrefKey.idlePill) }
    /// Claro por defecto (desde la 1.5). `SUSURRO_APPEARANCE` (light|dark|system) lo fuerza, útil para capturas.
    @MainActor static func applyAppearance() {
        let value = ProcessInfo.processInfo.environment["SUSURRO_APPEARANCE"]
            ?? UserDefaults.standard.string(forKey: PrefKey.appearance) ?? "light"
        switch value {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "system": NSApp.appearance = nil
        default: NSApp.appearance = NSAppearance(named: .aqua)
        }
    }

    /// Solo para pruebas por línea de comandos (`--correction full`).
    nonisolated(unsafe) static var correctionOverride: Correction?
    static var correction: Correction {
        if let o = correctionOverride { return o }
        guard fullCorrectionAllowed else { return .light }
        return Correction(rawValue: UserDefaults.standard.string(forKey: PrefKey.correction) ?? "") ?? .light
    }

    /// El modelo que deja «Completo» fuera: es pequeño y, al reescribir más, cambia lo que dijiste.
    static let lightOnlyModelID = "ligero"
    /// Con Ligero siempre corrige lo mínimo. Lo que elegiste queda guardado y vuelve al cambiar a Medio o Pesado.
    static var fullCorrectionAllowed: Bool {
        let model = localModelOverride ?? UserDefaults.standard.string(forKey: PrefKey.localModel) ?? "medio"
        return !(engine == .local && model == lightOnlyModelID)
    }
    /// Pruebas con `--model archivo.gguf`: el modo de ese archivo (Ligero, Medio…) y no el que tiene guardado la app.
    nonisolated(unsafe) static var localModelOverride: String?

    /// Cada línea del diccionario es una palabra ("Next.js") o un reemplazo ("next yes -> Next.js").
    /// Para pruebas: otro diccionario ("" = ninguno), sin tocar el tuyo.
    nonisolated(unsafe) static var dictionaryOverride: String?

    private static var dictionaryLines: [String] {
        (dictionaryOverride ?? UserDefaults.standard.string(forKey: PrefKey.dictionary) ?? "")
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
