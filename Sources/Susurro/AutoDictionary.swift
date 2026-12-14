import AppKit
import ApplicationServices

/// Autodiccionario: después de pegar un dictado, Susurro relee ese mismo campo (con el permiso de
/// Accesibilidad que ya tiene, y sin salir del Mac) hasta que envías el mensaje o pasan 3 minutos.
/// Si corriges a mano una palabra —"next yes" → "Next.js"—, te la propone para el Diccionario. Nunca
/// agrega nada solo. Con el registro de uso encendido, también guarda cómo quedó el texto.
@MainActor
final class AutoDictionary: ObservableObject {
    static let shared = AutoDictionary()

    struct Suggestion: Codable, Identifiable, Hashable {
        var id: String { from.lowercased() + "→" + to }
        let from: String
        let to: String
        var app: String?
        var count = 1
        var date = Date()
        /// Solo cambió mayúsculas o tildes: basta con la palabra.
        var isSpelling: Bool { from.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            == to.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    }

    @Published private(set) var suggestions: [Suggestion] = []
    private var ignored: Set<String> = []
    private var watching: Task<Void, Never>?

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: PrefKey.dictionarySuggestions),
           let saved = try? JSONDecoder().decode([Suggestion].self, from: data) { suggestions = saved }
        ignored = Set(d.stringArray(forKey: PrefKey.dictionaryIgnored) ?? [])
    }

    // MARK: - Mirar el campo después de pegar

    /// Se llama justo después de pegar. Busca el campo con el foco y lo vigila (ver `watch`).
    /// Sirve al autodiccionario y al registro de uso (¿corregiste a mano lo que dictaste?).
    func watchAfterPaste(_ pasted: String, dictation: String? = nil) {
        watching?.cancel()
        let learn = UserDefaults.standard.bool(forKey: PrefKey.learnCorrections)
        guard learn || Metrics.enabled, AXIsProcessTrusted(), TextUtil.words(pasted).count >= 2 else { return }
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        watching = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))   // que el pegado llegue
            guard let self, !Task.isCancelled else { return }
            guard let element = await Self.offMain({ Self.focusedElement() }) else {
                Metrics.log("edit_check", ["id": dictation ?? "", "outcome": "no se pudo leer", "app": app ?? "?"])
                return
            }
            await self.watch(element, pasted: pasted, app: app, dictation: dictation, offerSuggestions: learn)
        }
    }

    /// Vigila el campo donde se pegó y se queda con la última versión del texto dictado. Termina cuando:
    /// - el campo queda vacío: enviaste el mensaje (en un chat, Enter vacía la caja). Cuenta la versión
    ///   de justo antes, que es la que corregiste; no que "borraste todo".
    /// - dictas otra vez, el campo desaparece o el texto de alrededor cambió tanto que ya no se ubica.
    /// - pasan `seconds` (3 min).
    /// No se detiene en la primera pausa: si corriges una palabra, piensas y corriges otra, cuentan las dos.
    @discardableResult
    func watch(_ element: AXUIElement, pasted: String, app: String?, dictation: String? = nil,
               offerSuggestions: Bool = true, seconds: Double = 180, every: Double = 0.5) async -> [String: Any] {
        let started = Date()
        // El pegado puede tardar en llegar a la otra app (más si el Mac está cargado): hasta ~2 s.
        var found: (text: String, range: Range<String.Index>)?
        for attempt in 0..<6 where found == nil && !Task.isCancelled {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(350)) }
            if let text = await Self.offMain({ Self.value(of: element) }), text.count < 60_000,
               let range = text.range(of: pasted, options: .backwards) { found = (text, range) }
        }
        guard let found else {
            let fields: [String: Any] = ["id": dictation ?? "", "outcome": "no se pudo leer", "app": app ?? "?"]
            Metrics.log("edit_check", fields)
            return fields
        }
        let (initial, range) = found
        let before = String(initial[..<range.lowerBound].suffix(32))
        let after = String(initial[range.upperBound...].prefix(32))
        // Solo cuenta una versión que se repitió en dos lecturas seguidas: una foto a medio escribir
        // ("Next.j") o a medio borrar ("Camila Rest") no es tu corrección.
        var last = pasted
        var previous = pasted
        var end = "tiempo"
        // Si la lectura cambió, la siguiente va enseguida (0,15 s): así una corrección rápida alcanza a
        // repetirse antes de que envíes, cierres el campo o sigas escribiendo en otra parte.
        var wait = every
        let deadline = started.addingTimeInterval(seconds)
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { end = "nuevo dictado"; break }
            guard let now = await Self.offMain({ Self.value(of: element) }) else { end = "campo cerrado"; break }
            if now.trimmed.isEmpty {
                // Se vació mientras lo ibas borrando desde el final: lo borraste, no lo enviaste.
                if previous.count < last.count && last.hasPrefix(previous) {
                    end = "borrado"
                } else {
                    // Lo enviaste: lo último que se leyó es lo que mandaste, aunque se leyera una sola vez
                    // (si corriges y das Enter enseguida, no alcanzan a salir dos lecturas iguales).
                    end = "enviado"
                    last = previous
                }
                break
            }
            guard let region = Self.region(in: now, before: before, after: after) else { end = "texto movido"; break }
            if region.trimmed.isEmpty { end = "borrado"; break }   // quitaste el dictado: no es una corrección
            let stable = region == previous
            if stable { last = region }
            previous = region
            wait = stable ? every : 0.15
        }
        // Comparar un texto largo arma una matriz grande: fuera del hilo principal.
        let edited = last
        let (changed, fixes) = await Task.detached(priority: .utility) { () -> (Int, [(from: String, to: String)]) in
            let c = Self.changedWords(pasted: pasted, edited: edited)
            return (c, c > 0 ? Self.corrections(pasted: pasted, edited: edited) : [])
        }.value
        var suggested: [String] = []
        if offerSuggestions { suggested = offer(fixes, app: app) }
        let outcome = end == "borrado" ? "borrado" : changed > 0 ? "corregido" : "sin cambios"
        var fields: [String: Any] = ["id": dictation ?? "", "app": app ?? "?", "changed_words": changed, "outcome": outcome,
                                     "end": end, "watched_s": Date().timeIntervalSince(started), "suggested": suggested]
        if changed > 0 { fields["pasted"] = pasted; fields["edited"] = last }
        Metrics.log("edit_check", fields)
        return fields
    }

    /// Accesibilidad le pregunta a la otra app y espera su respuesta (hasta 0,3 s si está ocupada).
    /// Se hace fuera del hilo principal, para que presionar fn nunca tenga que esperar a otra app.
    nonisolated private static let axQueue = DispatchQueue(label: "susurro.accesibilidad", qos: .userInitiated)
    nonisolated static func offMain<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in axQueue.async { continuation.resume(returning: work()) } }
    }

    @discardableResult
    private func offer(_ found: [(from: String, to: String)], app: String?) -> [String] {
        let known = Set(Prefs.vocabulary.map { $0.lowercased() })
        var added: [String] = []
        for (from, to) in found.prefix(2) {
            let s = Suggestion(from: from, to: to, app: app)
            guard !ignored.contains(s.id), !known.contains(to.lowercased()) else { continue }
            if let i = suggestions.firstIndex(where: { $0.id == s.id }) {
                suggestions[i].count += 1
                suggestions[i].date = Date()
            } else {
                suggestions.insert(s, at: 0)
                added.append(to)
            }
        }
        save()
        if let first = added.first {
            // La píldora mide poco: una palabra larga se recorta para que se lea el aviso completo.
            let word = first.count > 11 ? String(first.prefix(10)) + "…" : first
            HUD.shared.flash("Sugerencia para tu Diccionario: «\(word)»", ifIdle: true)
        }
        return added
    }

    // MARK: - Aceptar o ignorar

    func accept(_ s: Suggestion) {
        let d = UserDefaults.standard
        let lines = (d.string(forKey: PrefKey.dictionary) ?? "").split(separator: "\n").map(String.init).filter { !$0.trimmed.isEmpty }
        let entry = s.from.lowercased() == s.to.lowercased() ? s.to : "\(s.from) -> \(s.to)"
        // Como en el Diccionario: una entrada con el mismo lado izquierdo reemplaza a la anterior (no dos reglas que chocan).
        let left = (entry.components(separatedBy: "->").first ?? entry).trimmed.lowercased()
        let kept = lines.filter { ($0.components(separatedBy: "->").first ?? $0).trimmed.lowercased() != left }
        d.set((kept + [entry]).joined(separator: "\n"), forKey: PrefKey.dictionary)
        Metrics.log("suggestion", ["action": "agregada", "from": s.from, "to": s.to])
        suggestions.removeAll { $0.id == s.id }
        save()
    }

    func ignore(_ s: Suggestion) {
        ignored.insert(s.id)
        UserDefaults.standard.set(Array(ignored), forKey: PrefKey.dictionaryIgnored)
        Metrics.log("suggestion", ["action": "ignorada", "from": s.from, "to": s.to])
        suggestions.removeAll { $0.id == s.id }
        save()
    }

    /// Capturas con datos de ejemplo: reemplaza las sugerencias sin guardarlas.
    func debugSet(_ list: [Suggestion]) { suggestions = list }

    private func save() {
        if let data = try? JSONEncoder().encode(suggestions) {
            UserDefaults.standard.set(data, forKey: PrefKey.dictionarySuggestions)
        }
    }

    // MARK: - Accesibilidad

    nonisolated static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.3)
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        if (subrole as? String) == (kAXSecureTextFieldSubrole as String) { return nil }   // contraseñas: nunca
        return element
    }

    nonisolated static func value(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    // MARK: - Comparar (sin estado, se puede probar solo)

    /// Lo que quedó entre el texto de antes y el de después del pegado.
    nonisolated static func region(in text: String, before: String, after: String) -> String? {
        var start = text.startIndex
        if !before.isEmpty {
            guard let r = text.range(of: before) else { return nil }
            start = r.upperBound
        }
        var end = text.endIndex
        if !after.isEmpty {
            guard let r = text.range(of: after, range: start..<text.endIndex) else { return nil }
            end = r.lowerBound
        }
        return String(text[start..<end])
    }

    /// Cuántas palabras del dictado cambiaste a mano: quitadas, reemplazadas o agregadas en medio
    /// (no cuenta texto nuevo escrito al final).
    nonisolated static func changedWords(pasted: String, edited: String) -> Int {
        let x = tokens(pasted).map(\.clean), y = tokens(edited).map(\.clean)
        guard x != y else { return 0 }
        // Textos muy largos: una estimación sin la matriz (1.500 × 1.500 serían ~18 MB), como el tope de `corrections`.
        guard x.count <= 400, y.count <= 400 else { return Set(x).symmetricDifference(Set(y)).count }
        var dp = Array(repeating: Array(repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in stride(from: x.count - 1, through: 0, by: -1) {
            for j in stride(from: y.count - 1, through: 0, by: -1) {
                dp[i][j] = x[i] == y[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        // Recorre la alineación: "=" igual, "-" quitada, "+" agregada.
        var ops: [Character] = []
        var i = 0, j = 0
        while i < x.count || j < y.count {
            if i < x.count, j < y.count, x[i] == y[j] { ops.append("="); i += 1; j += 1 }
            else if j < y.count, i == x.count || dp[i][j + 1] >= dp[i + 1][j] { ops.append("+"); j += 1 }
            else { ops.append("-"); i += 1 }
        }
        // Lo agregado después de la última palabra del dictado es texto nuevo, no una corrección.
        while ops.last == "+" { ops.removeLast() }
        return ops.filter { $0 != "=" }.count
    }

    /// Palabras que cambiaste a mano y que parecen nombres o términos ("next yes" → "Next.js").
    /// No cuenta textos que agregaste, ni cambios de palabras comunes ("casa" → "cosa"), ni reescrituras.
    nonisolated static func corrections(pasted: String, edited: String) -> [(from: String, to: String)] {
        let a = tokens(pasted), b = tokens(edited)
        guard !a.isEmpty, !b.isEmpty, a.count <= 400, b.count <= 400 else { return [] }
        // Exactas (con mayúsculas y tildes): "camila" → "Camila" también es una corrección.
        let x = a.map(\.clean), y = b.map(\.clean)
        // LCS clásico: qué palabras quedaron igual.
        var dp = Array(repeating: Array(repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in stride(from: x.count - 1, through: 0, by: -1) {
            for j in stride(from: y.count - 1, through: 0, by: -1) {
                dp[i][j] = x[i] == y[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var blocks: [(start: Int, del: [Token], ins: [Token])] = []
        var i = 0, j = 0
        var del: [Token] = [], ins: [Token] = [], start = 0
        func flush() {
            if !del.isEmpty || !ins.isEmpty { blocks.append((start, del, ins)) }
            del = []; ins = []
        }
        while i < x.count || j < y.count {
            if i < x.count, j < y.count, x[i] == y[j] {
                flush(); i += 1; j += 1
            } else if j < y.count, (i == x.count || dp[i][j + 1] >= dp[i + 1][j]) {
                if del.isEmpty && ins.isEmpty { start = i }
                ins.append(b[j]); j += 1
            } else {
                if del.isEmpty && ins.isEmpty { start = i }
                del.append(a[i]); i += 1
            }
        }
        flush()
        let changed = blocks.reduce(0) { $0 + $1.del.count }
        guard Double(changed) <= Double(a.count) * 0.4 + 1 else { return [] }   // lo reescribiste: no es una corrección

        var out: [(from: String, to: String)] = []
        for block in blocks where (1...3).contains(block.del.count) && (1...3).contains(block.ins.count) {
            let from = block.del.map(\.clean).joined(separator: " ")
            let to = block.ins.map(\.clean).joined(separator: " ")
            // "Restrepo" → "Rest" o "Next.js" → "Next.j": una foto a medio borrar o a medio escribir, no una corrección.
            // Más corta, para no descartar "camila" → "Camila" (en minúsculas es la misma palabra).
            let half = to.count < from.count && from.lowercased().hasPrefix(to.lowercased())
            guard from != to, !half, to.count <= 40, isTerm(to, from: from, sentenceStart: block.start == 0 || a[block.start - 1].endsSentence) else { continue }
            // Un error de la voz suena parecido a lo que dijiste; "Bueno" → "Vale" o "Juan" → "Pedro" es otra
            // palabra (cambiaste de opinión). Con cifras o símbolos ("next yes" → "Next.js") no se exige.
            if !to.contains(where: { $0.isNumber || ".-_@#+&/".contains($0) }) {
                let ka = TextUtil.words(from).map(TextUtil.soundKey).joined()
                let kb = TextUtil.words(to).map(TextUtil.soundKey).joined()
                if ka != kb, Double(TextUtil.levenshtein(ka, kb)) / Double(max(ka.count, kb.count, 1)) > 0.5 { continue }
            }
            out.append((from, to))
        }
        return out
    }

    /// ¿Parece un nombre, marca o término? (Next.js, iPhone, Medellín, GPT-5…)
    nonisolated private static func isTerm(_ to: String, from: String, sentenceStart: Bool) -> Bool {
        guard to.contains(where: \.isLetter) else { return false }   // "80" → "85" es un dato, no una palabra
        if to.contains(where: { $0.isNumber }) { return true }
        if to.contains(where: { ".-_@#+&/".contains($0) }) { return true }
        let words = to.split(separator: " ")
        // Mayúsculas en medio de la palabra (iPhone, GitHub) o en una palabra que no empieza oración.
        if words.contains(where: { $0.dropFirst().contains(where: \.isUppercase) }) { return true }
        if to.first?.isUppercase == true {
            let caseOnly = to.lowercased() == from.lowercased()
            return !(sentenceStart && caseOnly)   // "hola" → "Hola" al empezar una frase no cuenta
        }
        return false
    }

    struct Token {
        let raw: String
        var clean: String { raw.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?¿¡\"“”«»()[]'")) }
        var endsSentence: Bool { raw.last.map { ".!?\n".contains($0) } ?? false }
    }

    nonisolated private static func tokens(_ s: String) -> [Token] {
        s.split(whereSeparator: \.isWhitespace).map { Token(raw: String($0)) }.filter { !$0.clean.isEmpty }
    }
}
