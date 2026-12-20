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
    /// Por qué falló el último resumen con un servidor (límite de uso, tiempo…). Va aparte de `lastError`,
    /// que en Ajustes dice "Se pegó tu texto sin corregir" y es solo de los dictados.
    private(set) var lastSummaryError: String?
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
    /// Sube con cada startup, shutdown o borrado del modelo en uso: una carga que termina tarde (cambiaste de
    /// motor o de modelo mientras cargaba) ve que ya no es la vigente y no toca el estado ni descarga el nuevo.
    private var loadGeneration = 0
    /// El modelo que se está cargando ahora (para no cargar dos veces el mismo).
    private var loadingPath: String?

    init() {
        models.refresh()
        models.onReady = { [weak self] id in
            guard let self, id == self.models.selectedID, Prefs.engine == .local else { return }
            Task { await self.reload() }
        }
        // "Descargar y usar": el motor cambia cuando el modelo ya está en el disco, no antes.
        models.onUse = { [weak self] id in
            guard let self else { return }
            Task { await self.useModel(id) }
        }
    }

    var appleAvailable: Bool {
        if #available(macOS 26, *) { return SystemLanguageModel.default.isAvailable }
        return false
    }

    /// Por qué Apple Intelligence no está lista (nil si lo está): no es lo mismo apagada que descargándose.
    var appleProblem: String? {
        guard #available(macOS 26, *) else { return "Apple Intelligence necesita macOS 26" }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return "Este Mac no es compatible con Apple Intelligence"
        case .unavailable(.appleIntelligenceNotEnabled): return "Activa Apple Intelligence en Ajustes del Sistema"
        case .unavailable(.modelNotReady): return "Apple Intelligence se está descargando; vuelve a intentar en un rato"
        @unknown default: return "Apple Intelligence no está disponible en este Mac"
        }
    }

    var statusText: String {
        switch status {
        case .off: return "IA desactivada: el texto se pega tal como lo reconoce el Mac"
        case .needsModel:
            // Tu .gguf movido o borrado no se puede descargar: hay que elegirlo otra vez.
            return models.model.url == nil
                ? "No encuentro tu archivo \(models.model.file). Elígelo otra vez en Ajustes › Más opciones de IA"
                : "Falta descargar \(models.model.name) (\(models.sizeText), una sola vez)"
        case .needsSetup:
            // Con dirección y modelo puestos, lo que falta es aceptar el envío a esa nube.
            if let host = RemoteLLM.awaitingConsentHost { return RemoteLLM.consentText(host) }
            return "Falta elegir el servidor y el modelo en Ajustes › Más opciones de IA"
        case .loading: return "Cargando \(models.model.name)…"
        case .sleeping: return "\(models.model.name) en pausa para ahorrar memoria · se carga al presionar fn"
        case .ready:
            switch Prefs.engine {
            case .apple: return "Apple Intelligence lista"
            case .remote:
                guard let c = RemoteLLM.config else { return "Tu propia IA" }
                return "\(c.model) · \(RemoteLLM.isCloud(c.baseURL) ? "en la nube (\(c.baseURL.host ?? ""))" : "en tu Mac o tu red")"
            default:
                if let m = memoryGB {
                    // Como ModelFacts.ramGB: la memoria de Susurro más los pesos del .gguf (mapeados, no los cuenta).
                    let total = m + Double(ModelStore.fileSize(models.path)) / 1_073_741_824
                    return "\(models.model.name) listo · \(String(format: "%.1f", total).replacingOccurrences(of: ".", with: ",")) GB en memoria"
                }
                return "\(models.model.name) listo"
            }
        case .error(let e): return e
        }
    }

    // MARK: - Ciclo de vida

    func startup() async {
        // Este mismo modelo ya va cargando: no se carga dos veces (quien lo necesita espera con waitForReady).
        if Prefs.engine == .local, status == .loading, loadingPath == models.path.path { return }
        // Cada await de aquí abajo puede terminar cuando ya elegiste otra cosa: después de cada uno se mira
        // si esta carga sigue vigente antes de tocar el estado (antes salía un error falso o se descargaba
        // el modelo nuevo).
        loadGeneration += 1
        let gen = loadGeneration
        switch Prefs.engine {
        case .off:
            loadingPath = nil
            await unloadLocal()
            guard gen == loadGeneration else { return }
            status = .off
        case .apple:
            loadingPath = nil
            await unloadLocal()
            guard gen == loadGeneration else { return }
            if #available(macOS 26, *), appleAvailable {
                status = .ready
                appleSession(instructions: Prompts.cleanupSystem(vocabulary: [])).prewarm()
            } else {
                status = .error(appleProblem ?? "Apple Intelligence no está disponible en este Mac")
            }
        case .remote:
            loadingPath = nil
            await unloadLocal()
            guard gen == loadGeneration else { return }
            status = RemoteLLM.config == nil ? .needsSetup : .ready
        case .local:
            models.refresh()
            guard models.isReady else {
                loadingPath = nil
                await unloadLocal()
                guard gen == loadGeneration else { return }
                status = .needsModel
                return
            }
            let path = models.path.path
            if status == .ready, loadedPath == path { return }
            status = .loading
            loadingPath = path
            let name = models.model.name
            let t0 = Date()
            do {
                try await local.load(path: path)
            } catch {
                guard gen == loadGeneration else { return }
                loadedPath = nil
                loadingPath = nil
                status = .error("No pude cargar \(name). Prueba de nuevo o elige otro modelo.")
                return
            }
            guard gen == loadGeneration else { return }
            loadedPath = path
            do {
                // Deja en memoria las instrucciones: el primer dictado ya sale rápido. Las pocas palabras que
                // escribe sirven para medir lo rápido que va este modelo en este Mac (el plazo de los dictados).
                // Si el modelo no sabe conversar (sin plantilla de chat), se avisa en vez de fallar en silencio.
                _ = try await local.chat(cleanupMessages(for: "hola", local: true), maxTokens: 8)
            } catch {
                // Si ya elegiste otro modelo, descargar aquí lo quitaría de la memoria.
                guard gen == loadGeneration else { return }
                loadingPath = nil
                var templateMissing = false
                if case .templateFailed? = error as? LocalLLM.Failure { templateMissing = true }
                await unloadLocal()
                guard gen == loadGeneration else { return }
                status = .error(templateMissing ? "\(name) no sirve para corregir texto. Prueba la versión «instruct» o «it» del modelo."
                                                : "\(name) no funciona con Susurro. Prueba otro modelo.")
                return
            }
            guard gen == loadGeneration else { return }
            loadingPath = nil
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
        loadGeneration += 1   // una carga a medias ya no cuenta
        loadingPath = nil
        await unloadLocal()
        status = .off
    }

    func reload() async {
        lastError = nil   // el aviso era de la IA de antes
        // El mismo modelo ya va cargando: recargarlo sería cargarlo dos veces seguidas.
        if Prefs.engine == .local, status == .loading, loadingPath == models.path.path { return }
        status = .off
        await startup()
    }

    /// Elige un modo (Ligero, Medio, Pesado o tu modelo) y lo carga.
    func useModel(_ id: String) async {
        models.select(id)
        if id == ModelStore.customID { UserDefaults.standard.set("gguf", forKey: PrefKey.ownAI) }
        // Elegiste otro modelo mientras bajaba uno con «Descargar y usar»: ese ya no se activa solo al llegar.
        if models.useAfterDownload != id { models.useAfterDownload = nil }
        await setEngine(.local)
    }

    /// Único lugar donde cambia el motor: así se carga una sola vez.
    func setEngine(_ engine: Engine) async {
        // Otra IA (servidor, Apple, apagada): lo que baja ya no se activa solo al llegar (tampoco un enlace
        // de Hugging Face, que reemplaza a «Tu modelo» sin cambiar de IA).
        if engine != .local { models.useAfterDownload = nil }
        lastError = nil   // "Último problema" era de la IA de antes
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
        let active = id == models.selectedID
        if active {
            loadGeneration += 1   // si se estaba cargando, esa carga ya no cuenta
            loadingPath = nil
            await unloadLocal()
        }
        models.delete(id)
        if active { await reload() }   // borrar otro modelo no recarga el que estás usando
    }

    private func unloadLocal() async {
        await local.unload()
        loadedPath = nil
        memoryGB = nil
    }

    /// Se llama al presionar fn: si el modelo no está cargado, empieza a cargarlo mientras hablas.
    func prewarm() {
        idleTask?.cancel()   // no liberar la memoria mientras dictas (se vuelve a contar al terminar)
        // Si ya falló, no se recargan varios GB en cada fn: se reintenta con «Reintentar» o al cambiar de modelo.
        if case .error = status { return }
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
            self.status = .sleeping   // antes de liberar: un dictado que llegue ahora espera la recarga
            await self.unloadLocal()
            Metrics.log("model_unload", ["reason": "inactividad", "model": self.activeModelName])
        }
    }

    /// Ajustes cambió el tiempo: vuelve a contar desde ahora.
    func unloadSettingChanged() { if status == .ready { scheduleIdleUnload() } }

    /// Un dictado terminó sin pasar por la IA (toque de fn, Esc, "No escuché nada"): fn había detenido
    /// la cuenta para liberar la memoria y hay que volver a empezarla.
    func dictationEnded() { if status == .ready { scheduleIdleUnload() } }

    /// Espera a que la IA termine de cargar (si tarda más, ese dictado se pega sin corregir).
    private func waitForReady(upTo seconds: Double) async {
        let end = Date().addingTimeInterval(seconds)
        while status == .loading || status == .sleeping, Date() < end { try? await Task.sleep(for: .milliseconds(40)) }
    }

    // MARK: - Corrección de dictado

    /// Devuelve también cómo le fue a la IA con este dictado (con dos dictados seguidos, `lastOutcome`
    /// puede ser ya el del otro).
    func clean(_ raw: String) async -> (text: String, usedAI: Bool, outcome: CleanOutcome) {
        let basic = TextUtil.basicFix(raw)
        // Todo dictado pasa por la IA (si está encendida): también las frases que ya vienen limpias.
        guard Prefs.engine != .off else {
            lastOutcome = CleanOutcome()
            return (TextUtil.applyDictionary(basic), false, CleanOutcome())
        }
        var outcome = CleanOutcome(needed: true)
        defer { lastOutcome = outcome }
        // Una sola lectura: si cambias de modelo mientras corrige, la respuesta se juzga con el modo con que se pidió.
        let correction = Prefs.correction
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
                    // Nunca esperar sin límite: si en 5 s la IA ni empezó (va detrás de un resumen de reunión),
                    // se pega tu texto sin pulir. Ya empezada, su plazo depende de la velocidad del modelo.
                    let messages = cleanupMessages(for: raw, local: true, correction: correction), local = self.local, maxTokens = raw.count / 2 + 80
                    let startBy = Date().addingTimeInterval(5)
                    out = try await Self.firstOf(startWithin: 5) { started in
                        try await local.chat(messages, maxTokens: maxTokens, exact: true, startBy: startBy, onStart: started)
                    }
                }
            case .remote:
                // Sin streaming el servidor no manda nada hasta terminar: el tiempo crece con el dictado.
                // exact: si el modelo se quedó sin tokens (los que razonan gastan parte), falla en vez de
                // pegar un dictado al que le falta el final.
                out = try await RemoteLLM.chat(cleanupMessages(for: raw, correction: correction), maxTokens: raw.count / 2 + 120,
                                               timeout: 8 + Double(raw.count) / 100, exact: true)
            case .apple:
                if #available(macOS 26, *) { out = try await cleanApple(raw, correction: correction) }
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
        if let o = out, let good = Self.finalize(o, raw: raw, light: correction == .light) {
            outcome.used = true
            return (good, true, outcome)
        }
        lastRejected = out
        outcome.rejected = out
        return (TextUtil.applyDictionary(basic), false, outcome)
    }

    /// El resultado, o un error si en `seconds` la IA no empezó (va en la cola detrás de otra cosa). La
    /// cola de la IA no se puede saltar: esto devuelve apenas vence el plazo, sin esperar a que le toque.
    /// Una vez empezada, la IA tiene su propio plazo según su velocidad.
    nonisolated private static func firstOf(startWithin seconds: Double,
                                            _ work: @escaping @Sendable (@escaping @Sendable () -> Bool) async throws -> String) async throws -> String {
        final class Race: @unchecked Sendable {
            private let lock = NSLock(); private var started = false, done = false
            /// La IA empieza: solo si nadie se rindió todavía.
            func start() -> Bool { lock.withLock { if done { return false }; started = true; return true } }
            /// Venció el plazo de espera: solo cuenta si la IA no empezó.
            func expire() -> Bool { lock.withLock { if done || started { return false }; done = true; return true } }
            func finish() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
        }
        return try await withCheckedThrowingContinuation { continuation in
            let race = Race()
            Task {
                do { let value = try await work { race.start() }; if race.finish() { continuation.resume(returning: value) } }
                catch { if race.finish() { continuation.resume(throwing: error) } }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if race.expire() { continuation.resume(throwing: LocalLLM.Failure.timedOut) }
            }
        }
    }

    /// La respuesta de la IA pasa los frenos (no respondió, no recortó, no cambió demasiadas palabras) y
    /// queda con tus tildes y tu Diccionario. nil = se descarta y se usa tu texto.
    private static func finalize(_ out: String, raw: String, light: Bool) -> String? {
        guard let good = TextUtil.sanitize(out, original: raw), !TextUtil.changedTooMuch(good, raw: raw, light: light) else { return nil }
        // Las tildes de tu Diccionario ("Gómez") se quedan aunque la voz las haya escrito sin tilde.
        let keep = Set(Prefs.vocabulary.flatMap { TextUtil.words($0) })
        return TextUtil.applyDictionary(TextUtil.restoreAccents(good, raw: raw, keep: keep))
    }

    /// `local`: la IA integrada guarda en memoria lo que no cambia (instrucciones y ejemplos). Ahí el
    /// vocabulario de este dictado va después de los ejemplos, en una nota aparte (no dentro de <dictado>):
    /// en las instrucciones cambiaba el prompt desde el principio y había que releer todos los ejemplos.
    /// Con un servidor va en las instrucciones: algunas plantillas no aceptan instrucciones a mitad del chat.
    private func cleanupMessages(for raw: String, local: Bool = false, correction: Correction = Prefs.correction) -> [LocalLLM.Message] {
        let english = Prompts.isEnglish(raw)
        // Solo las palabras del Diccionario que suenan parecido a algo que dijiste.
        let vocabulary = TextUtil.relevantVocabulary(Prefs.vocabulary, for: raw)
        var messages = [LocalLLM.Message(role: "system",
                                         content: Prompts.cleanupSystem(vocabulary: local ? [] : vocabulary, english: english,
                                                                        correction: correction))]
        for (user, assistant) in Prompts.shots(english: english, correction: correction) {
            messages.append(.init(role: "user", content: Prompts.wrap(user)))
            messages.append(.init(role: "assistant", content: assistant))
        }
        if local, !vocabulary.isEmpty {
            messages.append(.init(role: "system", content: Prompts.vocabularyNote(vocabulary, english: english)))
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
    private func cleanApple(_ raw: String, correction: Correction = Prefs.correction) async throws -> String {
        guard appleAvailable else { throw LLMError.unavailable }
        let english = Prompts.isEnglish(raw)
        let vocabulary = TextUtil.relevantVocabulary(Prefs.vocabulary, for: raw)
        var instructions = Prompts.cleanupSystem(vocabulary: vocabulary, english: english, correction: correction)
            + (english ? "\n\nExamples:" : "\n\nEjemplos:")
        for (u, a) in Prompts.shots(english: english, correction: correction) { instructions += "\n\(Prompts.wrap(u))\n→ \(a)" }
        let session = appleSession(instructions: instructions)
        let r = try await session.respond(to: Prompts.wrap(raw),
                                          options: GenerationOptions(sampling: .greedy, maximumResponseTokens: raw.count / 2 + 80))
        return r.content
    }

    // MARK: - Resumen de reuniones

    func summarize(_ transcript: String) async -> String? {
        guard Prefs.engine != .off, !transcript.isEmpty else { return nil }
        lastSummaryError = nil
        idleTask?.cancel()   // no liberar la memoria a mitad del resumen
        // Si el modelo va cargando (lo acabas de elegir, abriste Susurro o estaba en pausa), se espera a que
        // termine: antes el resumen fallaba enseguida.
        if Prefs.engine == .local, status != .ready { await startup(); await waitForReady(upTo: 180) }
        // Ventana de 4096 tokens: se resume por partes y luego se unen las notas.
        let size = Prefs.engine == .apple ? 6000 : 8000
        var material = transcript
        // Por rondas: notas de cada parte; si las notas aún no caben, notas de las notas. Antes se cortaba
        // en 9.000 caracteres y la segunda mitad de una reunión larga (con sus tareas) desaparecía.
        var rounds = 0
        while material.count > size, rounds < 4 {
            rounds += 1
            var notes: [String] = []
            for c in Self.chunk(material, size: size) {
                var note = await generate(system: Prompts.chunkNotes, user: c, maxTokens: 500)
                if note == nil {
                    // Un segundo intento: el servicio pudo cortar por límite de uso (429) o el modelo pudo salir
                    // de la memoria. Saltarse la parte dejaba un resumen sin ese trozo (ni sus tareas) y sin aviso.
                    if Prefs.engine == .local {
                        await startup()
                        await waitForReady(upTo: 120)
                    } else {
                        try? await Task.sleep(for: .seconds(10))
                    }
                    note = await generate(system: Prompts.chunkNotes, user: c, maxTokens: 500)
                }
                guard let n = note else { return nil }   // mejor «no pude hacer el resumen» que uno incompleto
                notes.append(n)
            }
            material = notes.joined(separator: "\n")
        }
        guard var result = await generate(system: Prompts.summary, user: material, maxTokens: 900) else { return nil }
        result = TextUtil.plainFormulas(result.trimmed)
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
            idleTask?.cancel()   // una parte larga no debe ver salir el modelo de la memoria (el defer vuelve a contar)
            return (try? await local.chat(messages, maxTokens: maxTokens)).map(TextUtil.stripThinking)
        case .remote:
            do {
                return TextUtil.stripThinking(try await RemoteLLM.chat(messages, maxTokens: maxTokens, timeout: 120))
            } catch {
                // No va a "Último problema": ese aviso dice "Se pegó tu texto sin corregir" y aquí nadie dictó.
                // Reuniones muestra su propia nota con lastSummaryError.
                lastSummaryError = error.localizedDescription
                Metrics.log("summary_error", ["error": error.localizedDescription])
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
        // Una línea más larga que una parte se corta por oraciones (antes iba entera y no cabía).
        var lines: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = line
            while rest.count > size {
                let window = rest.prefix(size)
                let cut = window.range(of: ". ", options: .backwards).map { window.index($0.lowerBound, offsetBy: 1) }
                    ?? window.lastIndex(of: " ") ?? window.endIndex
                lines.append(rest[..<cut])
                rest = rest[cut...].drop { $0 == " " }
            }
            lines.append(rest)
        }
        for line in lines {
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
