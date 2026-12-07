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
        var note: String?
        let restartHint: String
    }

    @Published private(set) var targets: [Target] = []
    @Published private(set) var working = false
    @Published var message: String?

    var installed: [Target] { targets.filter(\.installed) }
    var anyConnected: Bool { targets.contains(where: \.connected) }

    nonisolated static var serverPath: String {
        Bundle.main.executablePath ?? "/Applications/Susurro.app/Contents/MacOS/Susurro"
    }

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
                   restartHint: "cierra y abre Claude"),
            Target(id: "claude-code", name: "Claude Code", what: "Terminal y app", kind: .claudeCode,
                   installed: Self.findCLI("claude") != nil, restartHint: "abre una sesión nueva"),
            Target(id: "cursor", name: "Cursor", what: "Editor con IA",
                   kind: .json(path: h + "/.cursor/mcp.json", key: "mcpServers", vscode: false),
                   installed: Self.exists("/Applications/Cursor.app") || Self.exists(h + "/.cursor"), restartHint: "reinicia Cursor"),
            Target(id: "vscode", name: "VS Code", what: "Copilot en modo agente",
                   kind: .json(path: h + "/Library/Application Support/Code/User/mcp.json", key: "servers", vscode: true),
                   installed: Self.exists("/Applications/Visual Studio Code.app"), restartHint: "reinicia VS Code"),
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
            case .json(let path, let key, _): list[i].connected = (Self.readJSON(path)?[key] as? [String: Any])?["susurro"] != nil
            case .toml(let path): list[i].connected = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").contains("[mcp_servers.susurro]")
            case .claudeCode: list[i].connected = false
            }
        }
        targets = list
        // Claude Code se pregunta con su comando (tarda un poco).
        if let cli = Self.findCLI("claude") {
            Task {
                let ok = await Task.detached { Self.run(cli, ["mcp", "get", "susurro"]).status == 0 }.value
                if let i = targets.firstIndex(where: { $0.id == "claude-code" }) { targets[i].connected = ok }
            }
        }
    }

    func connectAll() { apply(ids: installed.map(\.id), enabled: true) }
    func disconnectAll() { apply(ids: targets.filter(\.connected).map(\.id), enabled: false) }
    func set(_ id: String, enabled: Bool) { apply(ids: [id], enabled: enabled) }

    private func apply(ids: [String], enabled: Bool) {
        guard !ids.isEmpty else { return }
        working = true
        message = nil
        let chosen = targets.filter { ids.contains($0.id) }
        Task {
            var notes: [String] = []
            for t in chosen {
                let result = await Task.detached { Self.write(t, enabled: enabled) }.value
                switch result {
                case .success:
                    notes.append(enabled ? "\(t.name): listo (\(t.restartHint))." : "\(t.name): desconectado.")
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
            return r.status == 0 ? .success(()) : .failure(Problem(text: r.output.trimmed))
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
        let fm = FileManager.default
        var config: [String: Any] = [:]
        if fm.fileExists(atPath: path) {
            guard let parsed = readJSON(path) else {
                return .failure(Problem(text: "no pude leer su configuración (¿tiene comentarios?); no la toqué. Usa «Copiar configuración»"))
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
        let fm = FileManager.default
        var text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        if fm.fileExists(atPath: path) { backup(path) } else {
            guard enabled else { return .success(()) }
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        }
        // Quita la sección anterior (hasta el siguiente encabezado [..] o el final).
        var lines = text.components(separatedBy: "\n")
        if let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "[mcp_servers.susurro]" }) {
            var end = start + 1
            while end < lines.count, !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("[") { end += 1 }
            lines.removeSubrange(start..<end)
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

    nonisolated static func findCLI(_ name: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/\(name)", "\(home)/.claude/local/\(name)", "\(home)/.npm-global/bin/\(name)",
                          "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
