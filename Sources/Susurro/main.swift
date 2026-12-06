import Foundation

// `Susurro --mcp`: servidor para Claude (sin ventanas). Si no, la app normal.
if CommandLine.arguments.contains("--mcp") {
    MCPServer().run()
    exit(0)
}
// Prueba del botón "Conectar con Claude" sobre un archivo indicado en SUSURRO_CLAUDE_CONFIG.
if CommandLine.arguments.contains("--connect-test") {
    do {
        try ClaudeConnector.setDesktop(enabled: !CommandLine.arguments.contains("--off"))
        print("ok: \(ClaudeConnector.desktopConfigURL.path)")
    } catch {
        print("error: \(error)")
    }
    exit(0)
}
SusurroApp.main()
