import AppKit
import Foundation

/// "Conecta Susurro con tu IA": registra el servidor MCP de Susurro (`Susurro --mcp`, solo lectura) en las
/// apps de IA que tengas instaladas: Claude, Claude Code, Cursor, VS Code, Windsurf, LM Studio, Gemini CLI,
/// Codex… Solo agrega o quita la entrada "susurro"; el resto de cada configuración queda igual y la primera
/// vez se guarda un respaldo. Si un archivo no se puede leer (por ejemplo, tiene comentarios), no se toca.
@MainActor
final class AIConnector: ObservableObject {
    struct Target: Identifiable {
        enum Kind { case json(path: String, key: String, vscode: Bool), toml(path: String), claudeCode }
        let id: String
        let name: String
        let what: String
        let kind: Kind
        let installed: Bool
        var connected = false
        /// Hay una entrada "susurro", aunque apunte a otra copia (el DMG, una vieja en Descargas): se puede
        /// quitar o arreglar. `connected` además exige que apunte a esta.
        var present = false
        let restartHint: String
    }

    @Published private(set) var targets: [Target] = []
    @Published private(set) var working = false
    @Published var message: String?

    var installed: [Target] { targets.filter(\.installed) }
    var anyConnected: Bool { targets.contains(where: \.connected) }
    var anyPresent: Bool { targets.contains(where: \.present) }
    /// Cada consulta a Claude Code lleva su número: solo cuenta la respuesta más reciente.
    private var claudeCheck = 0

    /// Abierta desde el DMG o desde una copia temporal de macOS: esa ruta deja de existir al expulsar el
    /// disco o reiniciar, y las IA conectadas no encontrarían a Susurro.
    /// La misma regla que al abrir (aviso de mover a Aplicaciones): un disco externo con tus apps no cuenta.
    nonisolated static var runningFromTemporaryPlace: Bool { Paths.isTemporaryPlace(Bundle.main.bundlePath) }

    /// Donde queda Susurro al arrastrarla a Aplicaciones.
    nonisolated static let installedPath = "/Applications/Susurro.app/Contents/MacOS/Susurro"

    nonisolated static var serverPath: String {
        if runningFromTemporaryPlace, FileManager.default.isExecutableFile(atPath: installedPath) { return installedPath }
        return Bundle.main.executablePath ?? installedPath
    }

    /// Abierta desde un lugar temporal y sin copia en Aplicaciones: conectar escribiría una ruta que deja de
    /// existir. (`serverPath` es entonces el ejecutable que corre, que siempre existe: no sirve preguntar por él.)
    nonisolated static var needsMove: Bool { runningFromTemporaryPlace && serverPath == Bundle.main.executablePath }

    private static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    nonisolated static var claudeDesktopConfig: String {
        ProcessInfo.processInfo.environment["SUSURRO_CLAUDE_CONFIG"]
            ?? FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/Claude/claude_desktop_config.json"
    }

    /// La configuración para pegar en cualquier otra app compatible con MCP.
    nonisolated static var genericConfig: String {
        """
        {
          "mcpServers": {
            "susurro": {
              "command": "\(serverPath)",
              "args": ["--mcp"]
            }
          }
        }
        """
    }

    private static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    func refresh() {
        let h = Self.home
        var list: [Target] = [
            Target(id: "claude", name: "Claude", what: "App de escritorio",
                   kind: .json(path: Self.claudeDesktopConfig, key: "mcpServers", vscode: false),
                   installed: Self.exists("/Applications/Claude.app") || Self.exists((Self.claudeDesktopConfig as NSString).deletingLastPathComponent),
                   restartHint: "ciérrala con ⌘Q y ábrela de nuevo"),
            Target(id: "claude-code", name: "Claude Code", what: "Terminal y app", kind: .claudeCode,
                   installed: Self.findCLI("claude") != nil, restartHint: "abre una sesión nueva"),
            Target(id: "cursor", name: "Cursor", what: "Editor con IA",
                   kind: .json(path: h + "/.cursor/mcp.json", key: "mcpServers", vscode: false),
                   installed: Self.exists("/Applications/Cursor.app") || Self.exists(h + "/.cursor"), restartHint: "reinicia Cursor"),
            Target(id: "vscode", name: "VS Code", what: "Copilot en modo agente",
                   kind: .json(path: h + "/Library/Application Support/Code/User/mcp.json", key: "servers", vscode: true),
                   installed: Self.exists("/Applications/Visual Studio Code.app") || Self.exists(h + "/Library/Application Support/Code/User"),
                   restartHint: "reinicia VS Code"),
            Target(id: "windsurf", name: "Windsurf", what: "Editor con IA",
                   kind: .json(path: h + "/.codeium/windsurf/mcp_config.json", key: "mcpServers", vscode: false),
                   installed: Self.exists("/Applications/Windsurf.app") || Self.exists(h + "/.codeium/windsurf"), restartHint: "reinicia Windsurf"),
            Target(id: "lmstudio", name: "LM Studio", what: "Modelos locales",
                   kind: .json(path: h + "/.lmstudio/mcp.json", key: "mcpServers", vscode: false),
                   installed: Self.exists("/Applications/LM Studio.app") || Self.exists(h + "/.lmstudio"), restartHint: "reinicia LM Studio"),
            Target(id: "gemini", name: "Gemini CLI", what: "Terminal",
                   kind: .json(path: h + "/.gemini/settings.json", key: "mcpServers", vscode: false),
                   installed: Self.exists(h + "/.gemini") || Self.findCLI("gemini") != nil, restartHint: "abre una sesión nueva"),
            Target(id: "codex", name: "Codex", what: "OpenAI, terminal y app",
                   kind: .toml(path: h + "/.codex/config.toml"),
                   installed: Self.exists(h + "/.codex") || Self.findCLI("codex") != nil, restartHint: "abre una sesión nueva"),
        ]
        for i in list.indices {
            switch list[i].kind {
            // Conectada de verdad = apunta a esta Susurro (no a una copia vieja o al DMG ya expulsado).
            case .json(let path, let key, _):
                let entry = (Self.readJSON(path)?[key] as? [String: Any])?["susurro"] as? [String: Any]
                list[i].present = entry != nil
                list[i].connected = (entry?["command"] as? String) == Self.serverPath
            case .toml(let path):
                let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
                list[i].present = text.contains("[mcp_servers.susurro]")
                list[i].connected = list[i].present && text.contains("command = \"\(Self.serverPath)\"")
            case .claudeCode:
                // Mientras se vuelve a preguntar (~2 s) se conserva lo último que se supo: sin parpadear «Sin conectar».
                let old = targets.first { $0.id == "claude-code" }
                list[i].present = old?.present ?? false
                list[i].connected = old?.connected ?? false
            }
        }
        targets = list
        // Claude Code se pregunta con su comando (tarda un poco). Una respuesta vieja o que no llegó a tiempo no cambia nada.
        claudeCheck += 1
        let token = claudeCheck
        if let cli = Self.findCLI("claude") {
            Task {
                let r = await Task.detached { Self.run(cli, ["mcp", "get", "susurro"]) }.value
                guard token == claudeCheck, r.status != -2, let i = targets.firstIndex(where: { $0.id == "claude-code" }) else { return }
                targets[i].present = r.status == 0
                targets[i].connected = r.status == 0 && Self.pointsHere(r.output)
            }
        }
    }

    /// ¿La salida de `claude mcp get` ("  Command: /ruta" y luego "  Args: --mcp") apunta a esta Susurro?
    /// Se compara sin espacios ni saltos de línea, por si corta las líneas largas al no tener terminal.
    nonisolated private static func pointsHere(_ output: String) -> Bool {
        let squash: (String) -> String = { $0.filter { !$0.isWhitespace } }
        return squash(output).contains(squash("Command: \(serverPath)") + "Args:")
    }

    func connectAll() { apply(ids: installed.map(\.id), enabled: true) }
    /// También quita las entradas que apuntan a otra copia: si no, esa IA seguiría con un servidor roto (o leyendo
    /// tus reuniones desde la copia vieja) aunque aquí diga «Sin conectar».
    func disconnectAll() { apply(ids: targets.filter(\.present).map(\.id), enabled: false) }
    func set(_ id: String, enabled: Bool) { apply(ids: [id], enabled: enabled) }

    private func apply(ids: [String], enabled: Bool) {
        guard !ids.isEmpty else { return }
        // Desde el DMG (o una copia temporal) sin Susurro en Aplicaciones: la ruta dejaría de existir al expulsarlo.
        if enabled, Self.needsMove {
            message = "Primero arrastra Susurro a la carpeta Aplicaciones y ábrela desde ahí: así tus IA la encuentran siempre."
            return
        }
        working = true
        message = nil
        let chosen = targets.filter { ids.contains($0.id) }
        Task {
            var notes: [String] = []
            for t in chosen {
                let result = await Task.detached { Self.write(t, enabled: enabled) }.value
                switch result {
                case .success:
                    notes.append(enabled ? "\(t.name): conectada (\(t.restartHint))." : "\(t.name): desconectada.")
                case .failure(let error):
                    notes.append("\(t.name): \(error.localizedDescription)")
                }
            }
            message = notes.joined(separator: "\n")
            working = false
            refresh()
        }
    }

    // MARK: - Escribir cada configuración

    struct Problem: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    nonisolated private static func write(_ t: Target, enabled: Bool) -> Result<Void, Problem> {
        switch t.kind {
        case .json(let path, let key, let vscode):
            return setJSON(path: path, key: key, vscode: vscode, enabled: enabled)
        case .toml(let path):
            return setTOML(path: path, enabled: enabled)
        case .claudeCode:
            guard let cli = findCLI("claude") else { return .failure(Problem(text: "no encontré el comando claude")) }
            _ = run(cli, ["mcp", "remove", "susurro", "-s", "user"])
            guard enabled else { return .success(()) }
            let r = run(cli, ["mcp", "add", "-s", "user", "susurro", "--", serverPath, "--mcp"])
            let why = r.output.trimmed.isEmpty ? "no pude registrarla (código \(r.status))" : r.output.trimmed
            return r.status == 0 ? .success(()) : .failure(Problem(text: why))
        }
    }

    nonisolated static func readJSON(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        if data.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    nonisolated private static func backup(_ path: String) {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)
        let copy = url.deletingPathExtension().appendingPathExtension("backup-susurro." + url.pathExtension)
        if fm.fileExists(atPath: path), !fm.fileExists(atPath: copy.path) { try? fm.copyItem(at: url, to: copy) }
    }

    /// Agrega o quita solo "susurro" dentro de `key` ("mcpServers", o "servers" en VS Code).
    nonisolated static func setJSON(path: String, key: String, vscode: Bool, enabled: Bool) -> Result<Void, Problem> {
        // Si es un enlace (dotfiles), se lee, respalda y escribe el archivo real: así el enlace sigue intacto, se
        // conservan sus permisos (suele tener tokens de otros servidores) y el respaldo es una copia de verdad.
        let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let fm = FileManager.default
        var config: [String: Any] = [:]
        if fm.fileExists(atPath: path) {
            guard let parsed = readJSON(path) else {
                // VS Code espera "servers" con "type": "stdio": la configuración genérica no le sirve.
                return .failure(Problem(text: vscode
                    ? "no pude leer su mcp.json (¿tiene comentarios?); no lo toqué. Agrégala en VS Code con «MCP: Add Server»"
                    : "no pude leer su configuración (¿tiene comentarios?); no la toqué. Usa «Copiar configuración»"))
            }
            config = parsed
            backup(path)
        } else {
            guard enabled else { return .success(()) }
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        }
        var servers = config[key] as? [String: Any] ?? [:]
        if enabled {
            var entry: [String: Any] = ["command": serverPath, "args": ["--mcp"]]
            if vscode { entry["type"] = "stdio" }
            servers["susurro"] = entry
        } else {
            servers.removeValue(forKey: "susurro")
        }
        config[key] = servers
        do {
            let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            return .success(())
        } catch {
            return .failure(Problem(text: error.localizedDescription))
        }
    }

    /// Codex guarda sus servidores en TOML: [mcp_servers.susurro].
    nonisolated static func setTOML(path: String, enabled: Bool) -> Result<Void, Problem> {
        let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path   // enlaces: como en setJSON
        let fm = FileManager.default
        var text = ""
        if fm.fileExists(atPath: path) {
            // Si existe y no se puede leer, no se toca (antes se reescribía solo con la sección de Susurro).
            guard let existing = try? String(contentsOfFile: path, encoding: .utf8) else {
                return .failure(Problem(text: "no pude leer \((path as NSString).lastPathComponent); no lo toqué"))
            }
            text = existing
            backup(path)
        } else {
            guard enabled else { return .success(()) }
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        }
        // Quita la sección anterior (hasta el siguiente encabezado [..] o el final).
        var lines = text.components(separatedBy: "\n")
        if let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "[mcp_servers.susurro]" }) {
            var end = start + 1
            while end < lines.count, !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("[") { end += 1 }
            // Los comentarios y líneas en blanco justo antes del siguiente encabezado son de esa sección: se quedan.
            if end < lines.count {
                while end > start + 1 {
                    let t = lines[end - 1].trimmingCharacters(in: .whitespaces)
                    guard t.isEmpty || t.hasPrefix("#") else { break }
                    end -= 1
                }
            }
            lines.removeSubrange(start..<end)
            // Sin dos líneas en blanco seguidas donde estaba la sección.
            if start > 0, start < lines.count, lines[start - 1].trimmed.isEmpty, lines[start].trimmed.isEmpty { lines.remove(at: start) }
        }
        text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if enabled {
            text += (text.isEmpty ? "" : "\n\n") + "[mcp_servers.susurro]\ncommand = \"\(serverPath)\"\nargs = [\"--mcp\"]"
        }
        do {
            try (text + "\n").write(toFile: path, atomically: true, encoding: .utf8)
            return .success(())
        } catch {
            return .failure(Problem(text: error.localizedDescription))
        }
    }

    // MARK: - Comandos de terminal

    /// Donde suelen quedar los comandos de las IA de terminal: su instalador, npm global (también con nvm, fnm,
    /// volta, bun, pnpm, mise o asdf) y Homebrew. Una app abierta desde el Dock no tiene el PATH de tu terminal.
    nonisolated static func cliDirs() -> [String] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        // nvm y fnm: la versión de node más nueva (v22.11.0 va después de v9.0.0).
        func newest(_ dir: String, _ sub: String) -> String? {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
            return names.filter { $0.hasPrefix("v") }
                .max { $0.compare($1, options: .numeric) == .orderedAscending }
                .map { "\(dir)/\($0)\(sub)" }
        }
        let versions = [newest("\(home)/.nvm/versions/node", "/bin"),
                        newest("\(home)/Library/Application Support/fnm/node-versions", "/installation/bin"),
                        newest("\(home)/.local/share/fnm/node-versions", "/installation/bin")].compactMap { $0 }
        return ["\(home)/.local/bin", "\(home)/.claude/local", "\(home)/.npm-global/bin", "/opt/homebrew/bin", "/usr/local/bin",
                "\(home)/.volta/bin", "\(home)/.bun/bin", "\(home)/Library/pnpm", "\(home)/.local/share/pnpm",
                "\(home)/.local/share/mise/shims", "\(home)/.asdf/shims"] + versions
    }

    nonisolated static func findCLI(_ name: String) -> String? {
        cliDirs().map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Corre un comando con plazo: si se cuelga (sin internet, esperando una respuesta), se detiene en vez de
    /// dejar «Conecta tu IA» trabajando para siempre. Devuelve -2 si no respondió a tiempo.
    nonisolated static func run(_ path: String, _ args: [String], seconds: Double = 20) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        // Si el comando es un script de node (`#!/usr/bin/env node`), con nvm, volta o bun node vive en su misma carpeta.
        let dirs = [(path as NSString).deletingLastPathComponent] + cliDirs() + ["/usr/bin", "/bin"]
        env["PATH"] = dirs.joined(separator: ":") + ":" + (env["PATH"] ?? "")
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        final class Output: @unchecked Sendable { var data = Data() }   // lo escribe el hilo lector; se lee tras `wait`
        let output = Output()
        let reader = pipe.fileHandleForReading
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { output.data = reader.readDataToEndOfFile() }
        if group.wait(timeout: .now() + seconds) == .timedOut {
            p.terminate()
            return (-2, "no respondió a tiempo")
        }
        p.waitUntilExit()
        return (p.terminationStatus, String(data: output.data, encoding: .utf8) ?? "")
    }
}
