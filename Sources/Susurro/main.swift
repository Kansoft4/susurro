import Foundation

// `Susurro --mcp`: servidor para Claude (sin ventanas). Si no, la app normal.
if CommandLine.arguments.contains("--mcp") {
    MCPServer().run()
    exit(0)
}
// Prueba de "Conecta tu IA" sobre archivos de prueba: `--connect-test <archivo.json|archivo.toml> [--vscode] [--off]`.
if let i = CommandLine.arguments.firstIndex(of: "--connect-test"), i + 1 < CommandLine.arguments.count {
    let path = CommandLine.arguments[i + 1], off = CommandLine.arguments.contains("--off")
    let result = path.hasSuffix(".toml")
        ? AIConnector.setTOML(path: path, enabled: !off)
        : AIConnector.setJSON(path: path, key: CommandLine.arguments.contains("--vscode") ? "servers" : "mcpServers",
                              vscode: CommandLine.arguments.contains("--vscode"), enabled: !off)
    switch result {
    case .success: print("ok: \(path)")
    case .failure(let e): print("error: \(e.localizedDescription)")
    }
    exit(0)
}
// `Susurro --report [días]`: imprime el resumen del registro de uso.
if let i = CommandLine.arguments.firstIndex(of: "--report") {
    let days = CommandLine.arguments.count > i + 1 ? Int(CommandLine.arguments[i + 1]) ?? 7 : 7
    print(Metrics.report(days: days))
    exit(0)
}
SusurroApp.main()
