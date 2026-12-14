import AppKit
import SwiftUI

/// "Conecta tu IA": Susurro se conecta con las apps de IA que tengas (Claude, Cursor, VS Code, LM Studio…)
/// para que puedas preguntarles por tus reuniones y dictados.
struct ClaudeView: View {
    @ObservedObject var connector = AppModel.shared.ai
    @State private var copied = false
    @State private var showOthers = false

    private let examples = [
        "Revisa en Susurro mis reuniones de esta semana y dime qué tareas quedaron pendientes.",
        "¿Qué decidimos sobre precios en mi última reunión de Susurro?",
        "Busca en Susurro todo lo que dije sobre Instagram y hazme un resumen.",
    ]

    var body: some View {
        Page {
            PageHeader(title: "Conecta tu IA",
                       subtitle: "Pregúntale a la IA que ya usas por tus reuniones y dictados, en lenguaje normal.")

            Card(padding: 22) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        LogoMark(size: 42)
                        Image(systemName: "arrow.left.arrow.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.faint)
                        AIIconCarousel(size: 42)
                        Spacer()
                        if connector.anyConnected {
                            let n = connector.targets.filter(\.connected).count
                            Label(n == 1 ? "1 conectada" : "\(n) conectadas", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.green)
                        }
                    }
                    Text(summary)
                        .font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button(connector.installed.allSatisfy(\.connected) && !connector.installed.isEmpty
                               ? "Volver a conectar" : "Conectar con mis IA") { connector.connectAll() }
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(connector.working || connector.installed.isEmpty)
                        // También si solo quedan entradas que apuntan a otra copia: así se pueden quitar.
                        if connector.anyPresent {
                            Button("Desconectar todas") { connector.disconnectAll() }
                                .buttonStyle(SecondaryButtonStyle())
                                .disabled(connector.working)
                        }
                        if connector.working { ProgressView().controlSize(.small) }
                    }
                    if let message = connector.message {
                        Text(message).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 9) {
                SectionLabel(text: "En este Mac")
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        if connector.installed.isEmpty {
                            Text("No encontré apps de IA compatibles. Usa «Otra app» para conectarla a mano.")
                                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                                .padding(.horizontal, 18).padding(.vertical, 14)
                        }
                        ForEach(Array(connector.installed.enumerated()), id: \.element.id) { index, t in
                            if index > 0 { Hairline() }
                            ConnectionRow(target: t, working: connector.working) { connector.set(t.id, enabled: !t.connected) }
                        }
                        Hairline()
                        otherApp
                    }
                }
            }

            VStack(alignment: .leading, spacing: 9) {
                SectionLabel(text: "Pruébalo: pídele a tu IA")
                VStack(spacing: 8) {
                    ForEach(examples, id: \.self) { ExamplePrompt(text: $0) }
                }
            }

            Text("Susurro no envía nada por su cuenta. Cuando le pides algo a tu IA, ella lee aquí solo lo que necesita para responderte (de solo lectura), y ese texto viaja a ese servicio como cualquier mensaje tuyo.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            if !connector.working { connector.message = nil }   // el aviso de la visita anterior ya no aplica
            connector.refresh()
        }
    }

    private var summary: String {
        let names = connector.installed.map(\.name)
        if names.isEmpty { return "Funciona con cualquier app compatible con MCP: Claude, Cursor, VS Code, Windsurf, LM Studio, Gemini CLI, Codex y más." }
        if connector.anyConnected { return "Listo. Pídele a tu IA que revise Susurro: puede listar, buscar y leer tus reuniones y dictados, y ver cómo te fue." }
        // En español aunque el Mac esté en inglés ("Claude, Cursor y VS Code", no "and").
        let f = ListFormatter()
        f.locale = Locale(identifier: "es")
        let list = f.string(from: names) ?? names.joined(separator: ", ")
        return "Encontré \(list). Un clic y podrán leer tus reuniones y dictados cuando se lo pidas."
    }

    /// Cualquier otra app compatible con MCP (Zed, Raycast, Msty…): copiar la configuración.
    private var otherApp: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "plus.circle").font(.system(size: 15)).foregroundStyle(Theme.faint)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Otra app").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                        Text("Cualquier IA compatible con MCP").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                    Text("Pega esta configuración en la sección de servidores MCP de tu app").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    // Desde el instalador, la ruta que se copia desaparece al expulsarlo.
                    if AIConnector.needsMove {
                        Text("Primero mueve Susurro a Aplicaciones: esta ruta deja de existir al expulsar el instalador.")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // El texto toma todo el ancho libre (los botones no se encogen): con un Spacer en medio
                // se partía antes de tiempo y «tu app» quedaba sola abajo.
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(showOthers ? "Ocultar" : "Ver") { withAnimation(.easeOut(duration: 0.15)) { showOthers.toggle() } }
                    .buttonStyle(SecondaryButtonStyle())
                    .fixedSize()
                Button(copied ? "Copiada" : "Copiar configuración") {
                    Paster.copy(AIConnector.genericConfig)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }
                .buttonStyle(SecondaryButtonStyle())
                .fixedSize()
            }
            if showOthers {
                Text(AIConnector.genericConfig)
                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.bg))
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
    }
}

private struct ConnectionRow: View {
    let target: AIConnector.Target
    let working: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: target.connected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15)).foregroundStyle(target.connected ? Theme.green : Theme.faint)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(target.name).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                    Text(target.what).font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
                Text(status)
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            Button(target.connected ? "Desconectar" : "Conectar", action: toggle)
                .buttonStyle(SecondaryButtonStyle())
                .disabled(working)
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
    }

    private var status: String {
        if target.connected { return "Conectada · si aún no la ve, \(target.restartHint)" }
        // Tiene una entrada "susurro" con la ruta de otra copia (el DMG, una vieja): conectar la corrige.
        if target.present { return "Apunta a otra copia de Susurro · toca Conectar para arreglarla" }
        return "Sin conectar"
    }
}

private struct ExamplePrompt: View {
    let text: String
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Text("“\(text)”").font(Theme.serif(14.5)).italic().foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            CopyButton(text: text).opacity(hovering ? 1 : 0.35)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .onHover { hovering = $0 }
    }
}

/// Los íconos de las apps de IA con las que se conecta Susurro, uno tras otro.
/// Si la app está en este Mac se usa su propio ícono (el de tu versión); si no, el que trae Susurro.
enum AIIcons {
    struct Item { let name: String; let image: NSImage }

    /// Las IA compatibles, en orden: el ícono incluido (Resources/IA), su nombre y su app de Mac.
    private static let catalog: [(file: String, name: String, bundles: [String])] = [
        ("claude", "Claude", ["com.anthropic.claudefordesktop"]),
        // Solo las que se pueden conectar: Codex (no ChatGPT) y Gemini CLI (no la app Gemini, con el ícono incluido).
        ("openai", "Codex", ["com.openai.codex"]),
        ("gemini", "Gemini CLI", []),
        ("cursor", "Cursor", ["com.todesktop.230313mzl4w4u92"]),
        ("vscode", "VS Code", ["com.microsoft.VSCode"]),
        ("windsurf", "Windsurf", ["com.exafunction.windsurf"]),
        ("lmstudio", "LM Studio", ["ai.elementlabs.lmstudio"]),
    ]

    @MainActor static let all: [Item] = catalog.compactMap { entry in
        if let app = entry.bundles.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first {
            return Item(name: entry.name, image: NSWorkspace.shared.icon(forFile: app.path))
        }
        guard let url = Bundle.main.resourceURL?.appending(path: "IA/\(entry.file).png"),
              let image = NSImage(contentsOf: url) else { return nil }
        return Item(name: entry.name, image: image)
    }
}

struct AIIconCarousel: View {
    var size: CGFloat = 42
    /// Segundos que se queda cada ícono.
    var every: TimeInterval = 2.4
    @State private var index = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var nav = Navigation.shared
    private let icons = AIIcons.all

    var body: some View {
        // Los íconos de Mac traen su margen: el cuadro es un poco más grande para que el ícono mida `size`.
        let box = size * 1.24
        ZStack {
            if icons.indices.contains(index) {
                Image(nsImage: icons[index].image).resizable().interpolation(.high)
                    .frame(width: box, height: box)
                    .id(index)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: .top).combined(with: .opacity)))
            }
        }
        .frame(width: box, height: box)
        .clipped()
        .padding(-size * 0.12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(icons.map(\.name).joined(separator: ", "))
        .task(id: icons.count) {
            guard icons.count > 1, !nav.snapshotMode else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(every))
                withAnimation(.spring(duration: 0.55, bounce: 0.15)) { index = (index + 1) % icons.count }
            }
        }
    }
}
