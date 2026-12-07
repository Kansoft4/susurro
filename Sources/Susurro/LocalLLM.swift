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
        var errorDescription: String? {
            switch self {
            case .loadFailed: return "No pude cargar el modelo"
            case .contextFailed: return "No pude preparar el modelo"
            case .templateFailed: return "El modelo no tiene plantilla de chat"
            case .tokenizeFailed: return "No pude leer el texto"
            case .decodeFailed(let code): return "Error del modelo (\(code))"
            case .notLoaded: return "El modelo no está cargado"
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
    func chat(_ messages: [Message], maxTokens: Int) async throws -> String {
        try await run { try self.chatSync(messages, maxTokens: maxTokens) }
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

    private func chatSync(_ messages: [Message], maxTokens: Int) throws -> String {
        guard let context, let vocab, let sampler else { throw Failure.notLoaded }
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
        if tokens.count + maxTokens > nCtx {
            // Recorta por el principio si alguna vez el texto no cabe (no debería pasar con los resúmenes por partes).
            tokens = Array(tokens.suffix(max(1, nCtx - maxTokens - 8)))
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

        var output: [UInt8] = []
        var buffer = [CChar](repeating: 0, count: 256)
        for _ in 0..<maxTokens {
            let token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            let n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
            if n > 0 { output += buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) } }
            try decode([token], context)
            cached.append(token)
        }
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

/// Memoria que usa Susurro ahora mismo (incluye el modelo en la GPU), en GB.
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
