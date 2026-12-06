import SwiftUI

struct ClaudeView: View {
    @ObservedObject var claude = AppModel.shared.claude

    private let examples = [
        "Revisa en Susurro mis reuniones de esta semana y dime qué tareas quedaron pendientes.",
        "¿Qué decidimos sobre precios en mi última reunión de Susurro?",
        "Busca en Susurro todo lo que dije sobre Instagram y hazme un resumen.",
    ]

    var body: some View {
        Page {
            PageHeader(title: "Claude",
                       subtitle: "Conecta Susurro con Claude y pregúntale por tus reuniones y dictados, en lenguaje normal.")

            Card(padding: 22) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        LogoMark(size: 42)
                        Image(systemName: "arrow.left.arrow.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.faint)
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.ink)
                            .frame(width: 42, height: 42)
                            .overlay(Image(systemName: "sparkles").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.bg))
                        Spacer()
                        if claude.anyConnected {
                            Label("Conectado", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.green)
                        }
                    }
                    Text(claude.anyConnected
                         ? "Listo. Pídele a Claude que revise Susurro: puede listar, buscar y leer tus reuniones y dictados."
                         : "Un clic y Claude podrá leer tus reuniones y dictados cuando se lo pidas. Funciona con la app de Claude y con Claude Code.")
                        .font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button(claude.anyConnected ? "Volver a conectar" : "Conectar con Claude") { claude.connect() }
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(claude.working)
                        if claude.anyConnected {
                            Button("Desconectar") { claude.disconnect() }
                                .buttonStyle(SecondaryButtonStyle())
                                .disabled(claude.working)
                        }
                        if claude.working { ProgressView().controlSize(.small) }
                    }
                    if let message = claude.message {
                        Text(message).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Card(padding: 0) {
                VStack(spacing: 0) {
                    ConnectionRow(title: "Claude", subtitle: "App de escritorio", detail: claude.desktopDetail, ok: claude.desktopConnected)
                    Hairline()
                    ConnectionRow(title: "Claude Code", subtitle: "Terminal y app", detail: claude.codeDetail, ok: claude.codeConnected)
                }
            }

            VStack(alignment: .leading, spacing: 9) {
                SectionLabel(text: "Pruébalo: pídele a Claude")
                VStack(spacing: 8) {
                    ForEach(examples, id: \.self) { ExamplePrompt(text: $0) }
                }
            }

            Text("Susurro no envía nada por su cuenta. Cuando le pides algo a Claude, Claude lee aquí solo lo que necesita para responderte, y ese texto viaja a Claude como cualquier mensaje tuyo.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { claude.refresh() }
    }
}

private struct ConnectionRow: View {
    let title: String
    let subtitle: String
    let detail: String
    let ok: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15)).foregroundStyle(ok ? Theme.green : Theme.faint)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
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
