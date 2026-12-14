import Foundation
import llama

/// Motor de IA dentro de Susurro (llama.cpp con Metal). Sin servidores ni apps aparte:
/// el modelo vive en este proceso y se libera al cerrar Susurro.
///
/// Reutiliza la parte del prompt que no cambia entre llamadas (instrucciones y ejemplos), así que
/// cada corrección solo procesa tu frase: ~1 s en un Mac con Apple Silicon.
final class LocalLLM: @unchecked Sendable {
    struct Message {
        var role: String
        var content: String
    }

    enum Failure: LocalizedError {
        case loadFailed, contextFailed, templateFailed, tokenizeFailed, decodeFailed(Int32), notLoaded
        case tooLong, timedOut, truncated
        var errorDescription: String? {
            switch self {
            case .loadFailed: return "No pude cargar el modelo"
            case .contextFailed: return "No pude preparar el modelo"
            case .templateFailed: return "El modelo no tiene plantilla de chat"
            case .tokenizeFailed: return "No pude leer el texto"
            case .decodeFailed(let code): return "Error del modelo (\(code))"
            case .notLoaded: return "El modelo no está cargado"
            case .tooLong: return "El dictado es demasiado largo para la IA"
            case .timedOut: return "La IA tardó demasiado"
            case .truncated: return "La IA no alcanzó a terminar"
            }
        }
    }

    private let queue = DispatchQueue(label: "susurro.llm", qos: .userInitiated)
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var sampler: UnsafeMutablePointer<llama_sampler>?
    private var vocab: OpaquePointer?
    private var template: String?
    private var cached: [llama_token] = []
    /// Los modelos recurrentes o híbridos (Mamba, LFM, Qwen 3.5…) no pueden deshacer solo una parte de la
    /// memoria, así que con ellos no se adelanta borrador: se genera un token a la vez.
    private var canDraft = true
    /// Pasos de generación por segundo medidos en este Mac con el modelo cargado (cada paso deja al menos
    /// un token). Sirve para el plazo de los dictados.
    private var stepsPerSecond: Double?
    private static let backend: Void = {
        llama_log_set({ _, _, _ in }, nil)   // silencio: llama.cpp escribe mucho en la consola
        llama_backend_init()
    }()

    var isLoaded: Bool { queue.sync { context != nil } }

    func load(path: String, contextSize: UInt32 = 4096) async throws {
        try await run { try self.loadSync(path: path, contextSize: contextSize) }
    }

    func unload() async {
        try? await run { self.unloadSync() }
    }

    /// Genera la respuesta del asistente para una conversación (con su plantilla de chat).
    /// `exact`: corregir un dictado (el último mensaje). Si no cabe entero o la IA no alcanza a terminar,
    /// falla en vez de recortar (se pega tu texto sin pulir; nunca un dictado al que le falte el principio
    /// o el final). Tiene un plazo que depende de lo rápido que va el modelo en este Mac y del largo del
    /// dictado: así el Pesado en un Mac base no se rinde a mitad de un párrafo.
    /// `startBy`: si para entonces no ha empezado (va detrás de un resumen), se rinde. `onStart` avisa que
    /// empieza; si devuelve false (quien esperaba ya se rindió), no se hace nada.
    func chat(_ messages: [Message], maxTokens: Int, exact: Bool = false, startBy: Date? = nil,
              onStart: (@Sendable () -> Bool)? = nil) async throws -> String {
        try await run { try self.chatSync(messages, maxTokens: maxTokens, exact: exact, startBy: startBy, onStart: onStart) }
    }

    private func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try work()) } catch { continuation.resume(throwing: error) }
            }
        }
    }

    // MARK: - Carga

    private func loadSync(path: String, contextSize: UInt32) throws {
        _ = Self.backend
        unloadSync()
        var mparams = llama_model_default_params()
        mparams.n_gpu_layers = -1   // todo en la GPU (Metal)
        guard let model = llama_model_load_from_file(path, mparams) else { throw Failure.loadFailed }

        var cparams = llama_context_default_params()
        cparams.n_ctx = contextSize
        cparams.n_batch = 512
        cparams.n_ubatch = 512
        cparams.n_seq_max = 1
        let cores = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
        cparams.n_threads = Int32(cores)
        cparams.n_threads_batch = Int32(cores)
        cparams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
        cparams.swa_full = true          // permite reutilizar el prompt en modelos con ventana deslizante (Gemma 3)
        cparams.no_perf = true
        guard let context = llama_init_from_model(model, cparams) else {
            llama_model_free(model)
            throw Failure.contextFailed
        }

        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(chain, llama_sampler_init_greedy())   // determinista: corrige, no inventa

        self.model = model
        self.context = context
        self.sampler = chain
        self.vocab = llama_model_get_vocab(model)
        self.template = llama_model_chat_template(model, nil).map { String(cString: $0) }
        self.cached = []
        self.canDraft = !llama_model_is_recurrent(model) && !llama_model_is_hybrid(model)
        self.stepsPerSecond = nil
    }

    /// Anota la velocidad de una generación (promedio móvil: un dictado lento no lo cambia todo).
    private func measure(steps: Int, since start: Date) {
        let elapsed = Date().timeIntervalSince(start)
        guard steps >= 2, elapsed > 0 else { return }
        let speed = Double(steps) / elapsed
        stepsPerSecond = stepsPerSecond.map { 0.7 * $0 + 0.3 * speed } ?? speed
    }

    private func unloadSync() {
        if let sampler { llama_sampler_free(sampler) }
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        sampler = nil
        context = nil
        model = nil
        vocab = nil
        cached = []
    }

    // MARK: - Generación

    private func chatSync(_ messages: [Message], maxTokens: Int, exact: Bool, startBy: Date?,
                          onStart: (@Sendable () -> Bool)?) throws -> String {
        guard let context, let vocab, let sampler else { throw Failure.notLoaded }
        if let startBy, Date() > startBy { throw Failure.timedOut }
        if let onStart, !onStart() { throw Failure.timedOut }
        var prompt = try format(messages)
        // Modelos que "piensan" antes de responder (Qwen 3.5, LFM3): un bloque de pensamiento vacío
        // les indica que respondan directo, igual que enable_thinking=false.
        if let template, template.contains("<think>"), !prompt.hasSuffix("<think>\n\n</think>\n\n") {
            prompt += "<think>\n\n</think>\n\n"
        }
        if ProcessInfo.processInfo.environment["SUSURRO_DEBUG_PROMPT"] != nil {
            FileHandle.standardError.write(Data("--- prompt (final)\n\(prompt.suffix(400))\n".utf8))
        }
        var tokens = try tokenize(prompt)
        let nCtx = Int(llama_n_ctx(context))
        // Cuánto mide el dictado: la respuesta debería medir más o menos lo mismo.
        let dictation = try exact ? tokenize(messages.last?.content ?? "").count : 0
        var maxTokens = maxTokens
        if tokens.count + maxTokens > nCtx {
            let room = nCtx - tokens.count - 8
            if exact {
                // El tope (2 tokens por cada 4 letras) es holgado: si no cabe, basta con lugar para el dictado
                // y un poco más. Solo si ni eso cabe se pega sin pulir (si se pasa, se nota como .truncated).
                guard room >= Int(Double(dictation) * 1.2) + 8 else { throw Failure.tooLong }
                maxTokens = room
            } else {
                // Recorta por el principio si alguna vez el texto no cabe (no debería pasar con los resúmenes por partes).
                tokens = Array(tokens.suffix(max(1, nCtx - maxTokens - 8)))
            }
        }

        // Reutiliza lo que ya está en memoria (instrucciones y ejemplos) y procesa solo lo nuevo.
        let memory = llama_get_memory(context)
        var keep = zip(cached, tokens).prefix { $0 == $1 }.count
        if keep >= tokens.count { keep = tokens.count - 1 }   // siempre hay que evaluar el último token
        if keep < cached.count {
            if !llama_memory_seq_rm(memory, 0, Int32(keep), -1) {
                llama_memory_clear(memory, true)
                keep = 0
            }
        }
        cached = Array(tokens.prefix(keep))

        var pending = Array(tokens[keep...])
        while !pending.isEmpty {
            let chunk = Array(pending.prefix(512))
            try decode(chunk, context)
            cached += chunk
            pending.removeFirst(chunk.count)
        }

        // El plazo empieza al terminar de leer el prompt: sin contar lo que estuvo en la cola ni el cambio
        // de instrucciones. Al principio, sin medir aún, se supone un Mac lento.
        let deadline = exact ? Date().addingTimeInterval(2 + 1.5 * Double(dictation) / (stepsPerSecond ?? 4)) : nil
        if !canDraft || ProcessInfo.processInfo.environment["SUSURRO_NO_LOOKUP"] != nil {   // o pruebas: sin copiar del dictado
            return try generateStepwise(maxTokens: maxTokens, exact: exact, deadline: deadline, context, vocab, sampler)
        }
        return try generateCopying(from: tokens, maxTokens: maxTokens, exact: exact, deadline: deadline, context, vocab)
    }

    /// Un token a la vez: para los modelos que no admiten borrador (y para comparar en las pruebas).
    private func generateStepwise(maxTokens: Int, exact: Bool, deadline: Date?, _ context: OpaquePointer,
                                  _ vocab: OpaquePointer, _ sampler: UnsafeMutablePointer<llama_sampler>) throws -> String {
        var output: [UInt8] = []
        var buffer = [CChar](repeating: 0, count: 256)
        var finished = false
        let start = Date()
        var steps = 0
        defer { measure(steps: steps, since: start) }
        for _ in 0..<maxTokens {
            if let deadline, Date() > deadline { throw Failure.timedOut }
            let token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { finished = true; break }
            let n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
            if n > 0 { output += buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) } }
            try decode([token], context)
            cached.append(token)
            steps += 1
        }
        if exact, !finished, !llama_vocab_is_eog(vocab, llama_sampler_sample(sampler, context, -1)) { throw Failure.truncated }
        return String(decoding: output, as: UTF8.self)
    }

    /// "Copiar del dictado" (prompt lookup): casi todo lo que responde la IA ya está en tu dictado. En cada
    /// paso se adelantan hasta 10 tokens que siguen en el prompt a lo último que escribió, y el modelo los
    /// comprueba todos de una vez; se quedan los que habría escrito igual. El texto sale idéntico (la IA
    /// siempre elige la palabra más probable), pero un dictado largo tarda cerca de un tercio.
    private func generateCopying(from prompt: [llama_token], maxTokens: Int, exact: Bool, deadline: Date?,
                                 _ context: OpaquePointer, _ vocab: OpaquePointer) throws -> String {
        let memory = llama_get_memory(context)
        let nVocab = Int(llama_vocab_n_tokens(vocab))
        func best(_ i: Int32) -> llama_token {
            guard let logits = llama_get_logits_ith(context, i) else { return 0 }
            var top = 0
            var value = logits[0]
            for j in 1..<nVocab where logits[j] > value { value = logits[j]; top = j }
            return llama_token(top)
        }
        var output: [UInt8] = []
        var buffer = [CChar](repeating: 0, count: 256)
        func append(_ token: llama_token) {
            let n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
            if n > 0 { output += buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) } }
        }
        var generated: [llama_token] = []
        var next = best(-1)
        var finished = false
        let start = Date()
        var steps = 0
        defer { measure(steps: steps, since: start) }
        while generated.count < maxTokens {
            if llama_vocab_is_eog(vocab, next) { finished = true; break }
            if let deadline, Date() > deadline { throw Failure.timedOut }
            generated.append(next)
            append(next)
            if generated.count >= maxTokens { break }

            // Borrador: lo que sigue en el prompt tras la última vez que aparecen los últimos 3 (o 2) tokens.
            var draft: [llama_token] = []
            let history = Array(prompt.suffix(2)) + generated
            for size in [3, 2] where draft.isEmpty && history.count >= size {
                let key = Array(history.suffix(size))
                var i = prompt.count - size
                while i >= 0 {
                    if Array(prompt[i..<(i + size)]) == key {
                        let start = i + size
                        if start < prompt.count { draft = Array(prompt[start..<min(prompt.count, start + 10)]) }
                        break
                    }
                    i -= 1
                }
            }
            draft = Array(draft.prefix(max(0, maxTokens - generated.count)))

            let sequence = [next] + draft
            let past = Int32(cached.count)
            var batch = llama_batch_init(Int32(sequence.count), 0, 1)
            for (j, token) in sequence.enumerated() {
                batch.token[j] = token
                batch.pos[j] = past + Int32(j)
                batch.n_seq_id[j] = 1
                batch.seq_id[j]![0] = 0
                batch.logits[j] = 1
            }
            batch.n_tokens = Int32(sequence.count)
            let status = llama_decode(context, batch)
            llama_batch_free(batch)
            if status != 0 { throw Failure.decodeFailed(status) }
            steps += 1

            var accepted = 0
            var guess = best(0)
            while accepted < draft.count, guess == draft[accepted], !llama_vocab_is_eog(vocab, draft[accepted]),
                  generated.count < maxTokens {
                generated.append(draft[accepted])
                append(draft[accepted])
                accepted += 1
                guess = best(Int32(accepted))
            }
            cached += sequence.prefix(1 + accepted)
            // Descarta lo adelantado que no sirvió. Si la memoria no lo permite, no se sigue con un estado
            // que ya incluye tokens rechazados: se limpia y la llamada falla (se pega el texto sin pulir).
            if accepted < draft.count, !llama_memory_seq_rm(memory, 0, Int32(cached.count), -1) {
                llama_memory_clear(memory, true)
                cached = []
                throw Failure.decodeFailed(-1)
            }
            next = guess
        }
        if exact, !finished, !llama_vocab_is_eog(vocab, next) { throw Failure.truncated }
        return String(decoding: output, as: UTF8.self)
    }

    private func decode(_ tokens: [llama_token], _ context: OpaquePointer) throws {
        var tokens = tokens
        let status = tokens.withUnsafeMutableBufferPointer { buffer in
            llama_decode(context, llama_batch_get_one(buffer.baseAddress, Int32(buffer.count)))
        }
        if status != 0 { throw Failure.decodeFailed(status) }
    }

    private func format(_ messages: [Message]) throws -> String {
        guard let template else { throw Failure.templateFailed }
        // Formatos que llama.cpp aún no reconoce o que conviene armar a mano.
        if template.contains("<|turn>") { return Self.gemma4(messages) }
        do { return try applyTemplate(template, messages) } catch {
            if template.contains("<|im_start|>") { return Self.chatML(messages) }
            throw error
        }
    }

    /// Gemma 4: <|turn>system … <turn|>, <|turn>user … <turn|>, <|turn>model … <turn|>.
    static func gemma4(_ messages: [Message]) -> String {
        var out = ""
        for m in messages {
            let role = m.role == "assistant" ? "model" : m.role
            out += "<|turn>\(role)\n\(m.content.trimmingCharacters(in: .whitespacesAndNewlines))<turn|>\n"
        }
        return out + "<|turn>model\n"
    }

    static func chatML(_ messages: [Message]) -> String {
        messages.map { "<|im_start|>\($0.role)\n\($0.content)<|im_end|>\n" }.joined() + "<|im_start|>assistant\n"
    }

    private func applyTemplate(_ template: String, _ messages: [Message]) throws -> String {
        // Las cadenas C deben vivir mientras se aplica la plantilla.
        let roles = messages.map { strdup($0.role) }
        let contents = messages.map { strdup($0.content) }
        defer { (roles + contents).forEach { free($0) } }
        var chat = zip(roles, contents).map { llama_chat_message(role: $0, content: $1) }
        var capacity = Int32(messages.reduce(0) { $0 + $1.content.utf8.count } * 2 + 1024)
        for _ in 0..<2 {
            var buffer = [CChar](repeating: 0, count: Int(capacity))
            let n = llama_chat_apply_template(template, &chat, chat.count, true, &buffer, capacity)
            if n < 0 { throw Failure.templateFailed }
            if n <= capacity {
                return String(decoding: buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
            capacity = n + 1
        }
        throw Failure.templateFailed
    }

    private func tokenize(_ text: String) throws -> [llama_token] {
        guard let vocab else { throw Failure.notLoaded }
        let utf8Count = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(utf8Count) + 16)
        let n = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), true, true)
        guard n >= 0 else { throw Failure.tokenizeFailed }
        return Array(tokens.prefix(Int(n)))
    }
}

/// Memoria que usa Susurro ahora mismo, en GB (phys_footprint: sin los pesos del .gguf mapeados con mmap, que
/// igual ocupan RAM mientras el modelo está cargado).
func currentMemoryGB() -> Double? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return nil }
    return Double(info.phys_footprint) / 1_073_741_824
}
