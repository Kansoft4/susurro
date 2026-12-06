import Foundation

/// El botón "Conectar con Claude": registra `Susurro --mcp` en Claude (escritorio) y en Claude Code.
@MainActor
final class ClaudeConnector: ObservableObject {
    @Published private(set) var desktopInstalled = false
    @Published private(set) var desktopConnected = false
    @Published private(set) var codeCLI: String?
    @Published private(set) var codeConnected = false
    @Published private(set) var working = false
    @Published var message: String?

    var anyConnected: Bool { desktopConnected || codeConnected }

    var desktopDetail: String {
        if !desktopInstalled { return "No encontré la app de Claude" }
        return desktopConnected ? "Conectado · si aún no lo ve, cierra y abre Claude" : "Sin conectar"
    }

    var codeDetail: String {
        guard codeCLI != nil else { return "No encontré el comando claude" }
        return codeConnected ? "Conectado" : "Sin conectar"
    }

    nonisolated static var serverPath: String {
        Bundle.main.executablePath ?? "/Applications/Susurro.app/Contents/MacOS/Susurro"
    }

    nonisolated static var desktopConfigURL: URL {
        if let custom = ProcessInfo.processInfo.environment["SUSURRO_CLAUDE_CONFIG"] { return URL(fileURLWithPath: custom) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Claude/claude_desktop_config.json")
    }

    func refresh() {
        desktopInstalled = FileManager.default.fileExists(atPath: "/Applications/Claude.app")
            || FileManager.default.fileExists(atPath: Self.desktopConfigURL.deletingLastPathComponent().path)
        desktopConnected = (Self.readConfig()["mcpServers"] as? [String: Any])?["susurro"] != nil
        codeCLI = Self.findCLI()
        guard let cli = codeCLI else { codeConnected = false; return }
        Task {
            let ok = await Task.detached { Self.run(cli, ["mcp", "get", "susurro"]).status == 0 }.value
            codeConnected = ok
        }
    }

    func connect() { apply(enabled: true) }
    func disconnect() { apply(enabled: false) }

    private func apply(enabled: Bool) {
        working = true
        message = nil
        var notes: [String] = []
        if desktopInstalled {
            do {
                try Self.setDesktop(enabled: enabled)
                notes.append(enabled ? "Claude (escritorio): listo. Cierra y abre Claude para que vea Susurro."
                                     : "Claude (escritorio): desconectado.")
            } catch {
                notes.append("No pude editar la configuración de Claude: \(error.localizedDescription)")
            }
        }
        let cli = codeCLI
        Task {
            if let cli {
                let result = await Task.detached { () -> (status: Int32, output: String) in
                    _ = Self.run(cli, ["mcp", "remove", "susurro", "-s", "user"])
                    guard enabled else { return (0, "") }
                    return Self.run(cli, ["mcp", "add", "-s", "user", "susurro", "--", Self.serverPath, "--mcp"])
                }.value
                if result.status == 0 {
                    notes.append(enabled ? "Claude Code: listo." : "Claude Code: desconectado.")
                } else {
                    notes.append("Claude Code: \(result.output.trimmed)")
                }
            }
            message = notes.joined(separator: "\n")
            working = false
            refresh()
        }
    }

    // MARK: - Configuración de Claude (escritorio)

    nonisolated static func readConfig() -> [String: Any] {
        guard let data = try? Data(contentsOf: desktopConfigURL),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return json
    }

    /// Agrega o quita solo la entrada "susurro"; el resto de la configuración queda igual.
    /// La primera vez guarda un respaldo junto al archivo.
    nonisolated static func setDesktop(enabled: Bool) throws {
        let url = desktopConfigURL
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            let backup = url.deletingLastPathComponent().appending(path: "claude_desktop_config.backup-susurro.json")
            if !fm.fileExists(atPath: backup.path) { try? fm.copyItem(at: url, to: backup) }
        } else {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var config = readConfig()
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        if enabled {
            servers["susurro"] = ["command": serverPath, "args": ["--mcp"]]
        } else {
            servers.removeValue(forKey: "susurro")
        }
        config["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: config,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Claude Code

    nonisolated static func findCLI() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude",
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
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
