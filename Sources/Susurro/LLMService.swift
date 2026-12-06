import Foundation
import FoundationModels

/// Corrección y resúmenes con IA 100 % local, dentro de Susurro.
/// - Integrada (por defecto): Gemma 3 4B con llama.cpp. Se descarga en un clic, se carga al abrir
///   la app (respuesta instantánea) y se libera con ⌘Q.
/// - Apple Intelligence: si el Mac la tiene activada, sin descargar nada.
@MainActor
final class LLMService: ObservableObject {
    enum Status: Equatable {
        case off, needsModel, loading, ready, error(String)
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var memoryGB: Double?
    @Published private(set) var lastSeconds: Double?

    let models = ModelStore()
    private let local = LocalLLM()

    init() {
        models.refresh()
        models.onReady = { [weak self] in Task { await self?.startup() } }
    }

    var appleAvailable: Bool { SystemLanguageModel.default.isAvailable }

    var statusText: String {
        switch status {
        case .off: return "IA desactivada: el texto se pega tal como lo reconoce el Mac"
        case .needsModel: return "Falta descargar la IA (\(models.sizeText), una sola vez)"
        case .loading: return "Cargando \(models.model.name)…"
        case .ready:
            if Prefs.engine == .apple { return "Apple Intelligence lista" }
            if let m = memoryGB { return "\(models.model.name) listo · \(String(format: "%.1f", m)) GB en memoria" }
            return "\(models.model.name) listo"
        case .error(let e): return e
        }
    }

    // MARK: - Ciclo de vida

    func startup() async {
        switch Prefs.engine {
        case .off:
            await local.unload()
            status = .off
        case .apple:
            await local.unload()
            if appleAvailable {
                status = .ready
                appleSession(instructions: Prompts.cleanupSystem(vocabulary: Prefs.vocabulary)).prewarm()
            } else {
                status = .error("Apple Intelligence no está activada en este Mac")
            }
        case .local:
            models.refresh()
            guard models.isReady else { status = .needsModel; return }
            if status == .ready, local.isLoaded { return }
            status = .loading
            do {
                try await local.load(path: models.path.path)
                // Deja en memoria las instrucciones: el primer dictado ya sale rápido.
                _ = try? await local.chat(cleanupMessages(for: "hola"), maxTokens: 1)
                status = .ready
                memoryGB = currentMemoryGB()
            } catch {
                status = .error("No pude cargar la IA: \(error.localizedDescription)")
            }
        }
    }

    /// ⌘Q: libera el modelo.
    func shutdown() async {
        await local.unload()
        memoryGB = nil
        status = .off
    }

    func reload() async {
        status = .off
        await startup()
    }

    /// Se llama al presionar fn: si el modelo no está cargado, empieza a cargarlo mientras hablas.
    func prewarm() {
        if Prefs.engine == .local, status != .ready, status != .loading, models.isReady {
            Task { await startup() }
        }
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
        case .local:
            if status == .ready {
                out = try? await local.chat(cleanupMessages(for: raw), maxTokens: raw.count / 2 + 80)
            }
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

    private func cleanupMessages(for raw: String) -> [LocalLLM.Message] {
        var messages = [LocalLLM.Message(role: "system", content: Prompts.cleanupSystem(vocabulary: Prefs.vocabulary))]
        for (user, assistant) in Prompts.currentShots {
            messages.append(.init(role: "user", content: Prompts.wrap(user)))
            messages.append(.init(role: "assistant", content: assistant))
        }
        messages.append(.init(role: "user", content: Prompts.wrap(raw)))
        return messages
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
        switch Prefs.engine {
        case .local:
            guard status == .ready else { return nil }
            return try? await local.chat([.init(role: "system", content: system), .init(role: "user", content: user)],
                                         maxTokens: maxTokens)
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
        if !current.trimmed.isEmpty { chunks.append(current) }
        return chunks
    }
}

enum LLMError: LocalizedError {
    case unavailable
    var errorDescription: String? { "Modelo no disponible" }
}
