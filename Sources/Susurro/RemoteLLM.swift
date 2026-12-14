import Foundation

/// "Tu propia IA": cualquier servidor compatible con la API de chat de OpenAI.
/// Sirve para servidores en tu Mac (Ollama, LM Studio, llama-server) y para servicios en la nube
/// (Groq, OpenAI, OpenRouter, Mistral, Gemini…). La clave se guarda en el Llavero.
enum RemoteLLM {
    struct Preset: Identifiable {
        let id: String
        let name: String
        let url: String
        let needsKey: Bool
        let hint: String
    }

    static let presets: [Preset] = [
        Preset(id: "ollama", name: "Ollama", url: "http://localhost:11434/v1", needsKey: false,
               hint: "En tu Mac. Abre Ollama y descarga un modelo (ollama pull gemma3:4b)."),
        Preset(id: "lmstudio", name: "LM Studio", url: "http://localhost:1234/v1", needsKey: false,
               hint: "En tu Mac. En LM Studio, carga un modelo y activa el servidor local."),
        Preset(id: "groq", name: "Groq", url: "https://api.groq.com/openai/v1", needsKey: true,
               hint: "En la nube, muy rápido. Crea tu clave en console.groq.com."),
        Preset(id: "openai", name: "OpenAI", url: "https://api.openai.com/v1", needsKey: true,
               hint: "En la nube. Crea tu clave en platform.openai.com."),
        Preset(id: "openrouter", name: "OpenRouter", url: "https://openrouter.ai/api/v1", needsKey: true,
               hint: "En la nube, cientos de modelos con una sola clave (openrouter.ai)."),
        Preset(id: "custom", name: "Personalizado", url: "", needsKey: false,
               hint: "Cualquier servidor compatible con OpenAI: llama-server, Mistral, Gemini, Cerebras…"),
    ]

    struct Config {
        let baseURL: URL
        let model: String
        let apiKey: String?
        let presetID: String
    }

    enum Failure: LocalizedError {
        case notConfigured, badURL, server(String), badResponse, empty
        /// Dirección y modelo están, pero es una nube que aún no aceptaste (no es lo mismo que «falta configurar»).
        case needsConsent(String)
        /// Error HTTP del servidor. `detail` guarda su texto crudo (en inglés, a veces JSON): no se muestra,
        /// pero sirve para detectar ajustes que el modelo no acepta.
        case http(code: Int, detail: String, model: String)
        var errorDescription: String? {
            switch self {
            case .notConfigured: return "Falta configurar el servidor y el modelo"
            case .needsConsent(let host): return RemoteLLM.consentText(host)
            case .badURL: return "La dirección del servidor no es válida"
            case .server(let m): return m
            case .badResponse: return "El servidor respondió algo que no entiendo"
            case .empty: return "El modelo respondió vacío"
            case .http(404, _, let model) where !model.isEmpty:
                return "No encontré el modelo «\(model)» o la dirección en ese servidor. Revisa el nombre en «Ver modelos»."
            case .http(404, _, _): return "No encontré esa dirección en el servidor. Revísala."
            case .http(let code, _, _): return "El servidor respondió con un error (\(code))."
            }
        }
    }

    static var presetID: String { UserDefaults.standard.string(forKey: PrefKey.remotePreset) ?? "ollama" }
    static var preset: Preset { presets.first { $0.id == presetID } ?? presets[0] }

    static var config: Config? {
        let d = UserDefaults.standard
        let env = ProcessInfo.processInfo.environment   // SUSURRO_REMOTE_URL/MODEL: solo para pruebas
        let raw = (env["SUSURRO_REMOTE_URL"] ?? d.string(forKey: PrefKey.remoteURL) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (env["SUSURRO_REMOTE_MODEL"] ?? d.string(forKey: PrefKey.remoteModel) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = normalized(raw), !model.isEmpty else { return nil }
        // La nube solo con tu permiso (la alerta de «Usar esta IA») y solo para el servicio que aceptaste.
        // «Usar esta IA» ya lo pide; esto cubre lo que quedó de versiones en que los campos eran la IA en uso.
        if env["SUSURRO_REMOTE_URL"] == nil, !cloudAllowed(url) { return nil }
        return Config(baseURL: url, model: model, apiKey: Secrets.get(presetID), presetID: presetID)
    }

    /// La IA en uso apunta a una nube que aún no aceptaste (su dirección), o nil. Ahí `config` es nil pero
    /// no falta nada por configurar: falta tu permiso.
    static var awaitingConsentHost: String? {
        let d = UserDefaults.standard
        guard ProcessInfo.processInfo.environment["SUSURRO_REMOTE_URL"] == nil,
              let url = normalized(d.string(forKey: PrefKey.remoteURL) ?? ""),
              !(d.string(forKey: PrefKey.remoteModel) ?? "").trimmed.isEmpty, !cloudAllowed(url) else { return nil }
        return url.host ?? "ese servicio"
    }

    static func consentText(_ host: String) -> String {
        "Tus dictados no van a \(host) hasta que pulses «Usar esta IA» en «Más opciones de IA»"
    }

    /// La primera vez que se abre «Servidor o API», el borrador arranca con la IA en uso. Antes los campos
    /// eran la IA en uso: así nadie pierde lo que tenía escrito.
    static func seedDraft() {
        let d = UserDefaults.standard
        guard d.object(forKey: PrefKey.remoteDraftURL) == nil else { return }
        d.set(presetID, forKey: PrefKey.remoteDraftPreset)
        d.set(d.string(forKey: PrefKey.remoteURL) ?? presets[0].url, forKey: PrefKey.remoteDraftURL)
        d.set(d.string(forKey: PrefKey.remoteModel) ?? "", forKey: PrefKey.remoteDraftModel)
    }

    /// "localhost:11434" → "http://localhost:11434/v1"; quita "/chat/completions" si lo pegaron entero.
    static func normalized(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") {
            // "/" o ":" solos no tienen host (antes esto cerraba la app mientras escribías).
            guard let host = s.split(separator: "/").first?.split(separator: ":").first else { return nil }
            s = (isLocalHost(String(host)) ? "http://" : "https://") + s
        }
        for suffix in ["/chat/completions", "/completions", "/models"] where s.hasSuffix(suffix) { s.removeLast(suffix.count) }
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), url.host != nil else { return nil }
        if url.path.isEmpty, isLocalHost(url.host ?? "") { return url.appending(path: "v1") }
        return url
    }

    /// ¿El texto se queda en tu Mac o en tu red? (localhost, IP privada o nombre .local).
    static func isLocalHost(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if ["localhost", "::1", "0.0.0.0"].contains(h) || h.hasSuffix(".local") || h.hasPrefix("127.") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 172 && (16...31).contains(parts[1]))
    }

    static func isCloud(_ url: URL) -> Bool { !isLocalHost(url.host ?? "") }

    /// En tu Mac o tu red siempre; en la nube, solo el servicio que aceptaste en «Usar esta IA».
    static func cloudAllowed(_ url: URL) -> Bool {
        !isCloud(url) || UserDefaults.standard.string(forKey: PrefKey.remoteCloudHost) == url.host
    }

    /// Ajustes que algunos modelos no aceptan (p. ej. los de razonamiento de OpenAI): se recuerdan.
    nonisolated(unsafe) private static var quirks: [String: Set<String>] = [:]
    private static let lock = NSLock()

    /// `exact`: corregir un dictado. Si el modelo se quedó sin tokens (los que razonan gastan parte en
    /// pensar), falla en vez de devolver un dictado al que le falta el final.
    static func chat(_ messages: [LocalLLM.Message], maxTokens: Int, timeout: TimeInterval, exact: Bool = false,
                     config: Config? = RemoteLLM.config) async throws -> String {
        guard let config else { throw awaitingConsentHost.map { Failure.needsConsent($0) } ?? Failure.notConfigured }
        let key = config.baseURL.absoluteString + "|" + config.model
        for _ in 0..<3 {
            let q = lock.withLock { quirks[key] ?? [] }
            var body: [String: Any] = [
                "model": config.model,
                "messages": messages.map { ["role": $0.role, "content": $0.content] },
                "stream": false,
            ]
            if !q.contains("temperature") { body["temperature"] = 0 }
            body[q.contains("max_completion_tokens") ? "max_completion_tokens" : "max_tokens"] = maxTokens
            do {
                let json = try await request("chat/completions", config: config, body: body, timeout: timeout)
                guard let choices = json["choices"] as? [[String: Any]],
                      let message = choices.first?["message"] as? [String: Any] else { throw Failure.badResponse }
                let content = (message["content"] as? String) ?? ""
                guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.empty }
                if exact, (choices.first?["finish_reason"] as? String) == "length" { throw LocalLLM.Failure.truncated }
                return content
            } catch let error as Failure {
                // Solo los errores HTTP pueden ser un ajuste que el modelo no acepta (se mira el texto crudo).
                guard case .http(_, let detail, _) = error else { throw error }
                let m = detail.lowercased()
                var fix = q
                if m.contains("max_tokens"), !q.contains("max_completion_tokens") { fix.insert("max_completion_tokens") }
                if m.contains("temperature"), !q.contains("temperature") { fix.insert("temperature") }
                guard fix != q else { throw error }
                lock.withLock { quirks[key] = fix }
            }
        }
        throw Failure.badResponse
    }

    /// Los modelos que ofrece el servidor (GET /models), para elegir sin escribir el nombre.
    static func listModels(baseURL: URL, apiKey: String?) async throws -> [String] {
        let config = Config(baseURL: baseURL, model: "", apiKey: apiKey, presetID: "")
        let json = try await request("models", config: config, body: nil, timeout: 8)
        let data = (json["data"] as? [[String: Any]]) ?? (json["models"] as? [[String: Any]]) ?? []
        return data.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }.sorted()
    }

    private static func request(_ path: String, config: Config, body: [String: Any]?, timeout: TimeInterval) async throws -> [String: Any] {
        var req = URLRequest(url: config.baseURL.appending(path: path))
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Susurro", forHTTPHeaderField: "X-Title")
        if let key = config.apiKey, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.httpMethod = "POST"
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch let e as URLError {
            switch e.code {
            case .timedOut: throw Failure.server("El servidor tardó demasiado en responder")
            case .cannotConnectToHost, .cannotFindHost:
                // Sin puerto en la dirección no se escribe "mi-mac.local:".
                let host = config.baseURL.host ?? "el servidor"
                let place = config.baseURL.port.map { "\(host):\($0)" } ?? host
                throw Failure.server(isCloud(config.baseURL) ? "No pude conectar con \(host)"
                                                           : "No encuentro el servidor en \(place). ¿Está abierto?")
            case .notConnectedToInternet: throw Failure.server("Sin conexión a internet")
            default: throw Failure.server(e.localizedDescription)
            }
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let detail = (json["error"] as? [String: Any])?["message"] as? String ?? json["error"] as? String
                ?? String(data: data.prefix(300), encoding: .utf8) ?? ""
            switch http.statusCode {
            case 401, 403: throw Failure.server("La clave no es válida o no tiene permiso (\(http.statusCode))")
            case 429: throw Failure.server("Límite de uso alcanzado en el servicio (429)")
            // El texto del servidor (en inglés, a veces JSON) no se muestra: va en `detail` para detectar ajustes.
            default: throw Failure.http(code: http.statusCode, detail: detail, model: path == "chat/completions" ? config.model : "")
            }
        }
        return json
    }
}
