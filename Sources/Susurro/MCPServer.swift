import Foundation

/// Servidor MCP por stdio para que Claude lea (solo lectura) las reuniones y dictados de Susurro.
/// Claude lo arranca como `Susurro --mcp`; no abre ventanas ni usa el micrófono.
final class MCPServer {
    static let instructions = """
    Susurro es una app de dictado por voz 100 % local para Mac. Guarda en este Mac las reuniones transcritas \
    (con resumen, decisiones y tareas) y los dictados de la persona. Usa list_meetings para ver reuniones recientes, \
    search para encontrar un tema en reuniones y dictados, get_meeting para leer una reunión completa, \
    recent_dictations para ver lo último que dictó y usage_report para ver cómo le fue usando Susurro (tiempos, IA, correcciones). Al responder, menciona el título y la fecha de la reunión.
    """

    static let tools: [[String: Any]] = [
        [
            "name": "list_meetings",
            "title": "Listar reuniones",
            "description": "Lista las reuniones que Susurro transcribió en este Mac, de la más reciente a la más antigua, con título, fecha, duración y un adelanto del resumen.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "limit": ["type": "integer", "description": "Máximo de reuniones (por defecto 20)."],
                    "since": ["type": "string", "description": "Solo reuniones desde esta fecha (YYYY-MM-DD)."],
                ],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "get_meeting",
            "title": "Leer reunión",
            "description": "Devuelve una reunión completa en Markdown: resumen, decisiones, tareas y transcripción con quién dijo qué. Acepta el id de list_meetings/search o parte del título.",
            "inputSchema": [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "Id de la reunión (o parte del título)."]],
                "required": ["id"],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "search",
            "title": "Buscar en Susurro",
            "description": "Busca una palabra o frase (sin importar tildes ni mayúsculas) en todas las reuniones y dictados guardados. Devuelve los fragmentos con su reunión y momento.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Qué buscar."],
                    "limit": ["type": "integer", "description": "Máximo de resultados (por defecto 25)."],
                ],
                "required": ["query"],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "recent_dictations",
            "title": "Dictados recientes",
            "description": "Lista los textos que la persona dictó con la tecla fn, del más reciente al más antiguo.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "limit": ["type": "integer", "description": "Máximo de dictados (por defecto 20)."],
                    "since": ["type": "string", "description": "Solo desde esta fecha (YYYY-MM-DD)."],
                ],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "usage_report",
            "title": "Cómo le fue usando Susurro",
            "description": "Resumen del registro de uso de prueba: dictados, palabras, tiempos (voz e IA), qué modelo corrigió y cuánto, respuestas descartadas, dictados que la persona corrigió a mano después de pegar, reuniones, memoria y CPU, y en qué apps dicta. Solo hay datos si activó Ajustes › Tus datos › Registro de uso.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "days": ["type": "integer", "description": "Últimos N días (por defecto 7)."],
                    "examples": ["type": "boolean", "description": "Incluir ejemplos con texto: correcciones a mano, respuestas descartadas y los más lentos (por defecto true)."],
                ],
            ],
            "annotations": ["readOnlyHint": true],
        ],
    ]

    func run() {
        while let line = readLine(strippingNewline: true) {
            let text = line.trimmed
            guard !text.isEmpty, let data = text.data(using: .utf8),
                  let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            handle(message)
        }
    }

    private func handle(_ message: [String: Any]) {
        let id = message["id"]
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            reply(id, [
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "susurro", "title": "Susurro", "version": "1.0.0"],
                "instructions": Self.instructions,
            ])
        case "ping":
            reply(id, [String: Any]())
        case "tools/list":
            reply(id, ["tools": Self.tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let (text, isError) = call(name, args)
            reply(id, ["content": [["type": "text", "text": text]], "isError": isError])
        default:
            if let id { send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Método no soportado: \(method)"]]) }
        }
    }

    private func reply(_ id: Any?, _ result: [String: Any]) {
        guard let id else { return }   // las notificaciones no llevan respuesta
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func send(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    // MARK: - Herramientas

    private func call(_ name: String, _ args: [String: Any]) -> (String, Bool) {
        switch name {
        case "list_meetings": return (listMeetings(args), false)
        case "get_meeting": return getMeeting(args)
        case "search": return search(args)
        case "recent_dictations": return (recentDictations(args), false)
        case "usage_report": return (Metrics.report(days: Self.int(args["days"]) ?? 7, examples: args["examples"] as? Bool ?? true), false)
        default: return ("Herramienta desconocida: \(name)", true)
        }
    }

    private func listMeetings(_ args: [String: Any]) -> String {
        var docs = MeetingDoc.all()
        if let since = Self.day(args["since"]) { docs = docs.filter { $0.date >= since } }
        guard !docs.isEmpty else { return "No hay reuniones guardadas en Susurro todavía." }
        let limit = Self.int(args["limit"]) ?? 20
        let items = docs.prefix(limit).map { d -> String in
            var s = "### \(d.title)\n- id: `\(d.id)`\n- \(Self.longDate(d.date)) · \(d.minutes) min"
            if !d.snippet.isEmpty { s += "\n- \(d.snippet)" }
            return s
        }
        return "\(docs.count) reunión(es) en Susurro:\n\n" + items.joined(separator: "\n\n")
    }

    private func getMeeting(_ args: [String: Any]) -> (String, Bool) {
        guard let id = (args["id"] as? String)?.trimmed, !id.isEmpty else { return ("Falta el id de la reunión.", true) }
        let docs = MeetingDoc.all()
        let key = id.folded
        if let doc = docs.first(where: { $0.id == id })
            ?? docs.first(where: { $0.id.folded.contains(key) || $0.title.folded.contains(key) }) {
            return ("id: `\(doc.id)`\n\n" + doc.markdown, false)
        }
        return ("No encontré una reunión «\(id)». Usa list_meetings para ver los ids.", true)
    }

    private func search(_ args: [String: Any]) -> (String, Bool) {
        guard let query = (args["query"] as? String)?.trimmed, !query.isEmpty else { return ("Falta qué buscar.", true) }
        let key = query.folded
        let limit = Self.int(args["limit"]) ?? 25
        var hits: [String] = []
        for doc in MeetingDoc.all() {
            let header = "**\(doc.title)** (`\(doc.id)`, \(Self.longDate(doc.date)))"
            for line in doc.summary.split(separator: "\n") where line.folded.contains(key) {
                hits.append("\(header) · resumen: \(line.trimmed)")
            }
            for line in doc.transcript where line.text.folded.contains(key) {
                hits.append("\(header) · [\(line.time)] \(line.speaker): \(line.text)")
            }
        }
        for item in Self.history() where item.text.folded.contains(key) {
            hits.append("**Dictado** (\(Self.longDate(item.date))): \(item.text)")
        }
        guard !hits.isEmpty else { return ("Sin resultados para «\(query)» en Susurro.", false) }
        return ("\(hits.count) resultado(s) para «\(query)»:\n\n" + hits.prefix(limit).map { "- \($0)" }.joined(separator: "\n"), false)
    }

    private func recentDictations(_ args: [String: Any]) -> String {
        var items = Self.history()
        if let since = Self.day(args["since"]) { items = items.filter { $0.date >= since } }
        guard !items.isEmpty else { return "No hay dictados guardados." }
        let limit = Self.int(args["limit"]) ?? 20
        return items.prefix(limit).map { "- \(Self.longDate($0.date)): \($0.text)" }.joined(separator: "\n")
    }

    // MARK: - Utilidades

    private static func history() -> [HistoryItem] {
        guard let data = try? Data(contentsOf: Paths.history) else { return [] }
        return (try? JSONDecoder().decode([HistoryItem].self, from: data)) ?? []
    }

    private static func int(_ value: Any?) -> Int? {
        if let i = value as? Int { return max(1, i) }
        if let s = value as? String, let i = Int(s) { return max(1, i) }
        return nil
    }

    private static func day(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.date(from: String(s.prefix(10)))
    }

    static func longDate(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "es")
        df.dateFormat = "EEEE d 'de' MMMM 'de' yyyy, HH:mm"
        return df.string(from: date)
    }
}
