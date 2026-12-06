import Foundation
import FoundationModels

/// Corrección con IA 100 % local. Por defecto usa Ollama con Gemma 3 4B:
/// se carga al abrir la app (respuesta instantánea) y se descarga con Cmd+Q (libera la memoria).
@MainActor
final class LLMService: ObservableObject {
    enum Status: Equatable {
        case off, starting, loading, ready, error(String)
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var installedModels: [String] = []
    @Published private(set) var memoryGB: Double?
    @Published private(set) var lastSeconds: Double?

    private let base = URL(string: "http://127.0.0.1:11434")!
    private var serverProcess: Process?
    private var loadedModel: String?
    private var loadTask: Task<Void, Never>?
    private var supportsThink = true

    var appleAvailable: Bool { SystemLanguageModel.default.isAvailable }

    var statusText: String {
        switch status {
        case .off: return Prefs.engine == .off ? "IA desactivada" : "Apagada"
        case .starting: return "Iniciando Ollama…"
        case .loading: return "Cargando \(Prefs.ollamaModel)…"
        case .ready:
            if Prefs.engine == .apple { return "Apple Intelligence lista" }
            if let m = memoryGB { return "\(Prefs.ollamaModel) listo · \(String(format: "%.1f", m)) GB en memoria" }
            return "\(Prefs.ollamaModel) listo"
        case .error(let e): return e
        }
    }

    // MARK: - Ciclo de vida

    func startup() async {
        switch Prefs.engine {
        case .off:
            status = .off
        case .apple:
            if appleAvailable {
                status = .ready
                appleSession(instructions: Prompts.cleanupSystem(vocabulary: Prefs.vocabulary)).prewarm()
            } else {
                status = .error("Activa Apple Intelligence en Ajustes del Sistema")
            }
        case .ollama:
            status = .starting
            guard await ensureServer() else {
                status = .error("No encontré Ollama. Instálalo desde ollama.com")
                return
            }
            await refreshModels()
            await load()
        }
    }

    /// Cmd+Q: saca el modelo de la memoria y apaga Ollama si lo encendimos nosotros.
    func shutdown() async {
        loadTask?.cancel()
        if let m = loadedModel {
            _ = try? await post("api/generate", ["model": m, "keep_alive": 0], timeout: 3)
        }
        loadedModel = nil
        memoryGB = nil
        if let p = serverProcess, p.isRunning { p.terminate() }
        serverProcess = nil
        status = .off
    }

    func reload() async {
        if loadedModel != nil, Prefs.engine == .ollama, loadedModel == Prefs.ollamaModel {
            status = .loading
            loadedModel = nil   // recarga para dejar en caché las instrucciones nuevas
        }
        if let m = loadedModel, m != Prefs.ollamaModel || Prefs.engine != .ollama {
            _ = try? await post("api/generate", ["model": m, "keep_alive": 0], timeout: 3)
            loadedModel = nil
            memoryGB = nil
        }
        await startup()
    }

    /// Se llama al presionar fn: si el modelo no está cargado, empieza a cargarlo mientras hablas.
    func prewarm() {
        switch Prefs.engine {
        case .ollama:
            if status != .ready, status != .loading, status != .starting {
                Task { await startup() }
            }
        case .apple, .off:
            break
        }
    }

    private func serverUp() async -> Bool {
        var req = URLRequest(url: base.appending(path: "api/version"))
        req.timeoutInterval = 1
        return (try? await URLSession.shared.data(for: req)) != nil
    }

    private func ensureServer() async -> Bool {
        if await serverUp() { return true }
        let candidates = ["/opt/homebrew/bin/ollama", "/usr/local/bin/ollama",
                          "/Applications/Ollama.app/Contents/Resources/ollama"]
        guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["serve"]
        var env = ProcessInfo.processInfo.environment
        env["OLLAMA_FLASH_ATTENTION"] = "1"
        env["OLLAMA_KV_CACHE_TYPE"] = "q8_0"
        env["OLLAMA_MAX_LOADED_MODELS"] = "1"
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        serverProcess = p
        for _ in 0..<60 {
            if await serverUp() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    func refreshModels() async {
        guard let json = try? await get("api/tags"),
              let models = json["models"] as? [[String: Any]] else { return }
        installedModels = models.compactMap { $0["name"] as? String }.sorted()
    }

    /// Carga el modelo y deja en caché las instrucciones, para que el primer dictado ya sea rápido.
    private func load() async {
        let model = Prefs.ollamaModel
        if loadedModel == model, status == .ready { return }
        status = .loading
        do {
            _ = try await chat(model: model, system: Prompts.cleanupSystem(vocabulary: Prefs.vocabulary),
                               shots: Prompts.currentShots, user: Prompts.wrap("hola"), maxTokens: 1, timeout: 120)
            loadedModel = model
            status = .ready
            await refreshMemory()
        } catch {
            status = .error("No pude cargar \(model): \(error.localizedDescription)")
        }
    }

    private func refreshMemory() async {
        guard let json = try? await get("api/ps"),
              let models = json["models"] as? [[String: Any]],
              let m = models.first(where: { ($0["name"] as? String) == loadedModel }),
              let size = m["size"] as? Double else { return }
        memoryGB = size / 1_000_000_000
    }

    // MARK: - Corrección de dictado

    func clean(_ raw: String) async -> (text: String, usedAI: Bool) {
        let basic = TextUtil.basicFix(raw)
        guard Prefs.engine != .off, TextUtil.needsAI(raw) else {
            return (TextUtil.applyDictionary(basic), false)
        }
        let t0 = Date()
        var out: String?
        switch Prefs.engine {
        case .ollama:
            out = try? await chat(model: Prefs.ollamaModel,
                                  system: Prompts.cleanupSystem(vocabulary: Prefs.vocabulary),
                                  shots: Prompts.currentShots, user: Prompts.wrap(raw),
                                  maxTokens: raw.count / 2 + 80, timeout: 20)
            if out != nil, loadedModel == nil { loadedModel = Prefs.ollamaModel; status = .ready }
        case .apple:
            out = try? await cleanApple(raw)
        case .off:
            break
        }
        lastSeconds = Date().timeIntervalSince(t0)
        if let o = out, let good = TextUtil.sanitize(o, original: raw), !TextUtil.changedTooMuch(good, raw: raw) {
            return (TextUtil.applyDictionary(good), true)
        }
        return (TextUtil.applyDictionary(basic), false)
    }

    private func appleSession(instructions: String) -> LanguageModelSession {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        return LanguageModelSession(model: model, instructions: instructions)
    }

    private func cleanApple(_ raw: String) async throws -> String {
        guard appleAvailable else { throw LLMError.unavailable }
        var instructions = Prompts.cleanupSystem(vocabulary: Prefs.vocabulary) + "\n\nEjemplos:"
        for (u, a) in Prompts.currentShots { instructions += "\n\(Prompts.wrap(u))\n→ \(a)" }
        let session = appleSession(instructions: instructions)
        let r = try await session.respond(to: Prompts.wrap(raw),
                                          options: GenerationOptions(sampling: .greedy, maximumResponseTokens: raw.count / 2 + 80))
        return r.content
    }

    // MARK: - Resumen de reuniones

    func summarize(_ transcript: String) async -> String? {
        guard Prefs.engine != .off, !transcript.isEmpty else { return nil }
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
        switch Prefs.engine {
        case .ollama:
            return try? await chat(model: Prefs.ollamaModel, system: system, shots: [], user: user,
                                   maxTokens: maxTokens, timeout: 300)
        case .apple:
            guard appleAvailable else { return nil }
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
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { chunks.append(current) }
        return chunks
    }

    // MARK: - HTTP a Ollama

    private func chat(model: String, system: String, shots: [(String, String)], user: String,
                      maxTokens: Int, timeout: TimeInterval) async throws -> String {
        var messages: [[String: String]] = [["role": "system", "content": system]]
        for (u, a) in shots {
            messages.append(["role": "user", "content": Prompts.wrap(u)])
            messages.append(["role": "assistant", "content": a])
        }
        messages.append(["role": "user", "content": user])
        var body: [String: Any] = [
            "model": model, "messages": messages, "stream": false, "keep_alive": -1,
            "options": ["temperature": 0, "num_ctx": 4096, "num_predict": maxTokens],
        ]
        if supportsThink { body["think"] = false }
        let json: [String: Any]
        do {
            json = try await post("api/chat", body, timeout: timeout)
        } catch LLMError.server(let msg) where msg.contains("think") {
            supportsThink = false
            body.removeValue(forKey: "think")
            json = try await post("api/chat", body, timeout: timeout)
        }
        guard let msg = json["message"] as? [String: Any], let content = msg["content"] as? String else {
            throw LLMError.badResponse
        }
        return content
    }

    private func get(_ path: String) async throws -> [String: Any] {
        var req = URLRequest(url: base.appending(path: path))
        req.timeoutInterval = 3
        let (data, _) = try await URLSession.shared.data(for: req)
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func post(_ path: String, _ body: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        var req = URLRequest(url: base.appending(path: path))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            throw LLMError.server(json["error"] as? String ?? "HTTP \(http.statusCode)")
        }
        return json
    }
}

enum LLMError: LocalizedError {
    case unavailable, badResponse, server(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Modelo no disponible"
        case .badResponse: return "Respuesta inválida"
        case .server(let m): return m
        }
    }
}
