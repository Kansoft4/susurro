import Foundation
import FoundationModels

/// Corrección y resúmenes con IA.
/// - Integrada (por defecto): un modelo con llama.cpp dentro de Susurro (Ligero, Medio o Pesado, o tu
///   propio .gguf). Se descarga en un clic, se carga al abrir la app y se libera con ⌘Q.
/// - Tu propia IA: un servidor compatible con OpenAI (Ollama, LM Studio, Groq, OpenAI…).
/// - Apple Intelligence: si el Mac la tiene activada (macOS 26), sin descargar nada.
@MainActor
final class LLMService: ObservableObject {
    enum Status: Equatable {
        case off, needsModel, needsSetup, loading, sleeping, ready, error(String)
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var memoryGB: Double?
    @Published private(set) var lastSeconds: Double?
    @Published private(set) var loadSeconds: Double?
    /// El último problema de la IA (se muestra en Ajustes; antes fallaba en silencio).
    @Published private(set) var lastError: String?
    /// Lo que respondió la IA cuando el freno lo descartó (para las pruebas).
    private(set) var lastRejected: String?
    /// Cómo fue la última corrección (para el registro de uso).
    struct CleanOutcome { var needed = false; var used = false; var rejected: String?; var error: String?; var seconds = 0.0 }
    private(set) var lastOutcome = CleanOutcome()

    /// Nombre del modelo o servicio que corrige ahora (para el registro de uso).
    var activeModelName: String {
        switch Prefs.engine {
        case .local: return models.model.id == ModelStore.customID ? "Tu modelo: \(models.model.name)" : "\(models.model.tier) · \(models.model.name)"
        case .remote: return "Servidor: \(RemoteLLM.config?.model ?? "?")"
        case .apple: return "Apple Intelligence"
        case .off: return "Sin IA"
        }
    }

    let models = ModelStore()
    private let local = LocalLLM()
    private var loadedPath: String?
    private var idleTask: Task<Void, Never>?

    init() {
        models.refresh()
        models.onReady = { [weak self] id in
            guard let self, id == self.models.selectedID, Prefs.engine == .local else { return }
            Task { await self.reload() }
        }
    }

    var appleAvailable: Bool {
        if #available(macOS 26, *) { return SystemLanguageModel.default.isAvailable }
        return false
    }

    var statusText: String {
        switch status {
        case .off: return "IA desactivada: el texto se pega tal como lo reconoce el Mac"
        case .needsModel: return "Falta descargar \(models.model.name) (\(models.sizeText), una sola vez)"
        case .needsSetup: return "Falta elegir el servidor y el modelo en Ajustes › Más opciones de IA"
        case .loading: return "Cargando \(models.model.name)…"
        case .sleeping: return "\(models.model.name) en pausa para ahorrar memoria · se carga al presionar fn"
        case .ready:
            switch Prefs.engine {
            case .apple: return "Apple Intelligence lista"
            case .remote:
                guard let c = RemoteLLM.config else { return "Tu propia IA" }
                return "\(c.model) · \(RemoteLLM.isCloud(c.baseURL) ? "en la nube (\(c.baseURL.host ?? ""))" : "en tu Mac o tu red")"
            default:
                if let m = memoryGB { return "\(models.model.name) listo · \(String(format: "%.1f", m).replacingOccurrences(of: ".", with: ",")) GB en memoria" }
                return "\(models.model.name) listo"
            }
        case .error(let e): return e
        }
    }

    // MARK: - Ciclo de vida

    func startup() async {
        switch Prefs.engine {
        case .off:
            await unloadLocal()
            status = .off
        case .apple:
            await unloadLocal()
            if #available(macOS 26, *), appleAvailable {
                status = .ready
                appleSession(instructions: Prompts.cleanupSystem(vocabulary: Prefs.vocabulary)).prewarm()
            } else {
                status = .error("Apple Intelligence no está activada en este Mac")
            }
        case .remote:
            await unloadLocal()
            status = RemoteLLM.config == nil ? .needsSetup : .ready
        case .local:
            models.refresh()
            guard models.isReady else {
                await unloadLocal()
                status = .needsModel
                return
            }
            let path = models.path.path
            if status == .ready, loadedPath == path { return }
            if status == .loading { return }
            status = .loading
            let t0 = Date()
            do {
                try await local.load(path: path)
                loadedPath = path
            } catch {
                loadedPath = nil
                status = .error("No pude cargar \(models.model.name): \(error.localizedDescription)")
                return
            }
            do {
                // Deja en memoria las instrucciones: el primer dictado ya sale rápido.
                // Si el modelo no sabe conversar (sin plantilla de chat), se avisa en vez de fallar en silencio.
                _ = try await local.chat(cleanupMessages(for: "hola"), maxTokens: 1)
            } catch {
                await unloadLocal()
                status = .error("\(models.model.name) no funciona con Susurro: \(error.localizedDescription)")
                return
            }
            loadSeconds = Date().timeIntervalSince(t0)
            status = .ready
            memoryGB = currentMemoryGB()
            Metrics.log("model_load", ["model": activeModelName, "seconds": loadSeconds ?? 0, "memory_gb": memoryGB ?? 0])
            scheduleIdleUnload()
        }
    }

    /// ⌘Q: libera el modelo.
    func shutdown() async {
        idleTask?.cancel()
        await unloadLocal()
        status = .off
    }

    func reload() async {
        status = .off
        await startup()
    }

    /// Elige un modo (Ligero, Medio, Pesado o tu modelo) y lo carga.
    func useModel(_ id: String) async {
        models.select(id)
        if id == ModelStore.customID { UserDefaults.standard.set("gguf", forKey: PrefKey.ownAI) }
        await setEngine(.local)
    }

    /// Único lugar donde cambia el motor: así se carga una sola vez.
    func setEngine(_ engine: Engine) async {
        let d = UserDefaults.standard
        if engine != .off { d.set(engine.rawValue, forKey: PrefKey.lastEngine) }
        if engine == .remote { d.set("remote", forKey: PrefKey.ownAI) }
        if engine == .apple { d.set("apple", forKey: PrefKey.ownAI) }
        d.set(engine.rawValue, forKey: PrefKey.engine)
        Metrics.log("engine", ["engine": engine.rawValue, "model": activeModelName])
        await reload()
    }

    /// Borra un modelo descargado; si era el que estaba en uso, primero lo descarga de la memoria.
    func deleteModel(_ id: String) async {
        if id == models.selectedID { await unloadLocal() }
        models.delete(id)
        await reload()
    }

    private func unloadLocal() async {
        await local.unload()
        loadedPath = nil
        memoryGB = nil
    }

    /// Se llama al presionar fn: si el modelo no está cargado, empieza a cargarlo mientras hablas.
    func prewarm() {
        if Prefs.engine == .local, status != .ready, status != .loading, models.isReady {
            Task { await startup() }
        }
    }

    // MARK: - Liberar memoria si no se usa

    /// Tras `Prefs.unloadAfter` minutos sin dictar, el modelo sale de la memoria (vuelve al presionar fn).
    private func scheduleIdleUnload() {
        idleTask?.cancel()
        let env = ProcessInfo.processInfo.environment["SUSURRO_UNLOAD_SECONDS"].flatMap(Double.init)
        let seconds = env ?? Double(Prefs.unloadAfter * 60)
        guard Prefs.engine == .local, seconds > 0 else { return }
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.status == .ready, Prefs.engine == .local else { return }
            await self.unloadLocal()
            self.status = .sleeping
            Metrics.log("model_unload", ["reason": "inactividad", "model": self.activeModelName])
        }
    }

    /// Ajustes cambió el tiempo: vuelve a contar desde ahora.
    func unloadSettingChanged() { if status == .ready { scheduleIdleUnload() } }

    /// Espera a que la IA termine de cargar (si tarda más, ese dictado se pega sin corregir).
    private func waitForReady(upTo seconds: Double) async {
        let end = Date().addingTimeInterval(seconds)
        while status == .loading || status == .sleeping, Date() < end { try? await Task.sleep(for: .milliseconds(40)) }
    }

    // MARK: - Corrección de dictado

    func clean(_ raw: String) async -> (text: String, usedAI: Bool) {
        let basic = TextUtil.basicFix(raw)
        // Todo dictado pasa por la IA (si está encendida): también las frases que ya vienen limpias.
        guard Prefs.engine != .off else {
            lastOutcome = CleanOutcome()
            return (TextUtil.applyDictionary(basic), false)
        }
        var outcome = CleanOutcome(needed: true)
        defer { lastOutcome = outcome }
        let t0 = Date()
        var out: String?
        lastRejected = nil
        do {
            switch Prefs.engine {
            case .local:
                if status == .loading || status == .sleeping {
                    prewarm()   // por si no se presionó fn (botón de la píldora, pruebas)
                    await waitForReady(upTo: 2.5)
                }
                if status == .ready {
                    out = try await local.chat(cleanupMessages(for: raw), maxTokens: raw.count / 2 + 80)
                }
            case .remote:
                out = try await RemoteLLM.chat(cleanupMessages(for: raw), maxTokens: raw.count / 2 + 120, timeout: 8)
            case .apple:
                if #available(macOS 26, *) { out = try await cleanApple(raw) }
            case .off:
                break
            }
            if out != nil { lastError = nil }
            if out == nil, Prefs.engine == .local { outcome.error = "la IA no estaba lista (\(status))" }
        } catch {
            lastError = error.localizedDescription
            outcome.error = error.localizedDescription
        }
        lastSeconds = Date().timeIntervalSince(t0)
        outcome.seconds = lastSeconds ?? 0
        scheduleIdleUnload()
        if let o = out, let good = Self.finalize(o, raw: raw, light: Prefs.correction == .light) {
            outcome.used = true
            return (good, true)
        }
        lastRejected = out
        outcome.rejected = out
        return (TextUtil.applyDictionary(basic), false)
    }

    /// La respuesta de la IA pasa los frenos (no respondió, no recortó, no cambió demasiadas palabras) y
    /// queda con tus tildes y tu Diccionario. nil = se descarta y se usa tu texto.
    private static func finalize(_ out: String, raw: String, light: Bool) -> String? {
        guard let good = TextUtil.sanitize(out, original: raw), !TextUtil.changedTooMuch(good, raw: raw, light: light) else { return nil }
        return TextUtil.applyDictionary(TextUtil.restoreAccents(good, raw: raw))
    }

    private func cleanupMessages(for raw: String) -> [LocalLLM.Message] {
        let english = Prompts.isEnglish(raw)
        var messages = [LocalLLM.Message(role: "system", content: Prompts.cleanupSystem(vocabulary: Prefs.vocabulary, english: english))]
        for (user, assistant) in Prompts.shots(english: english) {
            messages.append(.init(role: "user", content: Prompts.wrap(user)))
            messages.append(.init(role: "assistant", content: assistant))
        }
        messages.append(.init(role: "user", content: Prompts.wrap(raw)))
        return messages
    }

    /// Botón "Probar" de Tu propia IA: corrige una frase de ejemplo con la configuración que está en pantalla.
    func testRemote(_ config: RemoteLLM.Config) async -> (ok: Bool, text: String, seconds: Double) {
        let sample = "eh nos vemos el lunes a las tres no perdón el martes a las cuatro en la oficina"
        let t0 = Date()
        do {
            let out = try await RemoteLLM.chat(cleanupMessages(for: sample), maxTokens: 120, timeout: 20, config: config)
            let text = TextUtil.sanitize(out, original: sample) ?? out.trimmed
            return (true, text, Date().timeIntervalSince(t0))
        } catch {
            return (false, error.localizedDescription, Date().timeIntervalSince(t0))
        }
    }

    @available(macOS 26, *)
    private func appleSession(instructions: String) -> LanguageModelSession {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        return LanguageModelSession(model: model, instructions: instructions)
    }

    @available(macOS 26, *)
    private func cleanApple(_ raw: String) async throws -> String {
        guard appleAvailable else { throw LLMError.unavailable }
        let english = Prompts.isEnglish(raw)
        var instructions = Prompts.cleanupSystem(vocabulary: Prefs.vocabulary, english: english) + (english ? "\n\nExamples:" : "\n\nEjemplos:")
        for (u, a) in Prompts.shots(english: english) { instructions += "\n\(Prompts.wrap(u))\n→ \(a)" }
        let session = appleSession(instructions: instructions)
        let r = try await session.respond(to: Prompts.wrap(raw),
                                          options: GenerationOptions(sampling: .greedy, maximumResponseTokens: raw.count / 2 + 80))
        return r.content
    }

    // MARK: - Resumen de reuniones

    func summarize(_ transcript: String) async -> String? {
        guard Prefs.engine != .off, !transcript.isEmpty else { return nil }
        if Prefs.engine == .local, status != .ready { await startup() }
        // Ventana de 4096 tokens: se resume por partes y luego se unen las notas.
        let chunks = Self.chunk(transcript, size: Prefs.engine == .apple ? 6000 : 8000)
        var material = transcript
        if chunks.count > 1 {
            var notes: [String] = []
            for c in chunks {
                if let n = await generate(system: Prompts.chunkNotes, user: c, maxTokens: 500) { notes.append(n) }
            }
            material = notes.joined(separator: "\n")
            if material.count > 9000 { material = String(material.prefix(9000)) }
        }
        guard var result = await generate(system: Prompts.summary, user: material, maxTokens: 900) else { return nil }
        result = result.trimmed
        // Los modelos pequeños a veces omiten la última sección: se pide aparte.
        if !result.contains("### Tareas"), let tasks = await generate(system: Prompts.tasksOnly, user: material, maxTokens: 300) {
            let lines = tasks.split(separator: "\n").map(String.init).filter { !$0.trimmed.hasPrefix("#") && !$0.trimmed.isEmpty }
            result += "\n\n### Tareas y próximos pasos\n" + (lines.isEmpty ? "- Ninguna registrada" : lines.joined(separator: "\n"))
        }
        return result
    }

    func meetingTitle(from summary: String) async -> String? {
        guard let raw = await generate(system: Prompts.title, user: String(summary.prefix(3000)), maxTokens: 30) else { return nil }
        let first = raw.split(separator: "\n").first.map(String.init) ?? raw
        let title = first.trimmingCharacters(in: CharacterSet(charactersIn: " \"“”«»#*.:")).trimmed
        return title.isEmpty || title.count > 80 ? nil : title
    }

    private func generate(system: String, user: String, maxTokens: Int) async -> String? {
        let messages = [LocalLLM.Message(role: "system", content: system), .init(role: "user", content: user)]
        defer { scheduleIdleUnload() }
        switch Prefs.engine {
        case .local:
            guard status == .ready else { return nil }
            return (try? await local.chat(messages, maxTokens: maxTokens)).map(TextUtil.stripThinking)
        case .remote:
            do {
                return TextUtil.stripThinking(try await RemoteLLM.chat(messages, maxTokens: maxTokens, timeout: 120))
            } catch {
                lastError = error.localizedDescription
                return nil
            }
        case .apple:
            guard #available(macOS 26, *), appleAvailable else { return nil }
            let r = try? await appleSession(instructions: system)
                .respond(to: user, options: GenerationOptions(sampling: .greedy, maximumResponseTokens: maxTokens))
            return r?.content
        case .off:
            return nil
        }
    }

    static func chunk(_ text: String, size: Int) -> [String] {
        var chunks: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if current.count + line.count > size, !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            current += line + "\n"
        }
        if !current.trimmed.isEmpty { chunks.append(current) }
        return chunks
    }
}

enum LLMError: LocalizedError {
    case unavailable
    var errorDescription: String? { "Modelo no disponible" }
}
