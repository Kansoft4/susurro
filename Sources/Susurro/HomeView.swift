import AppKit
import SwiftUI

struct HomeView: View {
    @ObservedObject var app = AppModel.shared
    @ObservedObject var models = AppModel.shared.llm.models
    @ObservedObject private var statsStore = StatsStore.shared
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue

    var body: some View {
        Page {
            SetupIssues()
            VStack(alignment: .leading, spacing: 9) {
                Text(greeting).font(.system(size: 27, weight: .bold)).kerning(-0.4).foregroundStyle(Theme.ink)
                HStack(spacing: 6) {
                    Text("Mantén")
                    KeyCap(label: "fn")
                    Text("y habla en cualquier app. Suelta para pegar.")
                }
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.muted)
            }
            if engine == Engine.local.rawValue && !models.isReady {
                AISetupCard(models: models, compact: true)
            }
            // Sin dictados, una fila de ceros sobre «Tus dictados aparecerán aquí» no dice nada.
            if !statsStore.items.isEmpty { StatsRow(stats: app.stats) }
            HistoryList(items: app.history)
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let base = hour < 12 ? "Buenos días" : (hour < 19 ? "Buenas tardes" : "Buenas noches")
        guard !Paths.isDemo, let name = NSFullUserName().split(separator: " ").first else { return base }
        return "\(base), \(name)"
    }
}

private struct StatsRow: View {
    let stats: AppModel.Stats
    @State private var hovering = false

    var body: some View {
        // Un botón (no un toque): así también se abre con VoiceOver y con el teclado.
        Button { Navigation.shared.pane = .stats } label: {   // más detalle en Estadísticas
            // Las tres cifras en una sola tarjeta, sin íconos, como Récords en Estadísticas.
            Card(padding: 0) {
                HStack(alignment: .top, spacing: 0) {
                    StatCard(value: stats.wordsWeek.formatted(.number.locale(Locale(identifier: "es"))),
                             label: plural(stats.wordsWeek, "palabra esta semana", "palabras esta semana"))
                    StatCard(value: stats.wpm.map { "\($0)" } ?? "—", label: "palabras por minuto")
                    // Igual que en Estadísticas: «12 h 34 min», no «754 min».
                    StatCard(value: minutesText(Double(stats.minutesSaved)), label: "ahorrados frente a escribir")
                }
                .padding(16)
                // Es un botón: bajo el mouse se marca como las filas del historial, sin salirse de las esquinas.
                .background(hovering ? Theme.hover : Color.clear)   // es un botón: con 0,35 no se veía en oscuro
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Ver todas las estadísticas")
    }
}

/// Una cifra con su etiqueta, dentro de la tarjeta de StatsRow.
private struct StatCard: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.ink).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 12)
    }
}

private struct HistoryList: View {
    let items: [HistoryItem]

    var body: some View {
        if items.isEmpty {
            EmptyHistory()
        } else {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(groups, id: \.title) { group in
                    VStack(alignment: .leading, spacing: 9) {
                        // «Sábado 13 de diciembre», no «sábado…»: el rótulo ya no se pasa a mayúsculas.
                        SectionLabel(text: group.title.capitalizedFirst)
                        Card(padding: 0) {
                            VStack(spacing: 0) {
                                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 { Hairline() }
                                    HistoryRow(item: item)
                                }
                            }
                            // El fondo de la fila bajo el mouse se salía por las esquinas redondeadas.
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private var groups: [(title: String, items: [HistoryItem])] {
        let calendar = Calendar.current
        let df = DateFormatter()
        df.locale = Locale(identifier: "es")
        df.dateFormat = "EEEE d 'de' MMMM"
        var result: [(title: String, items: [HistoryItem])] = []
        for item in items.prefix(80) {
            let title: String
            if calendar.isDateInToday(item.date) { title = "Hoy" }
            else if calendar.isDateInYesterday(item.date) { title = "Ayer" }
            else { title = df.string(from: item.date) }
            if result.last?.title == title {
                result[result.count - 1].items.append(item)
            } else {
                result.append((title, [item]))
            }
        }
        return result
    }
}

private struct HistoryRow: View {
    let item: HistoryItem
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(item.date.formatted(.dateTime.hour().minute().locale(Locale(identifier: "es"))))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.muted)
                .frame(width: 42, alignment: .leading)   // el ancho de la hora, como la fecha en Reuniones
            Text(item.text)
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.ink)
                .lineSpacing(2.5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            CopyButton(text: item.text).opacity(hovering ? 1 : 0)
        }
        .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 12)
        .background(hovering ? Theme.hover.opacity(0.35) : Color.clear)
        .onHover { hovering = $0 }
    }
}

private struct EmptyHistory: View {
    @AppStorage(PrefKey.idlePill) private var idlePill = true

    var body: some View {
        Card(padding: 34) {
            VStack(spacing: 14) {
                LogoMark(size: 46)
                Text("Tus dictados aparecerán aquí").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                VStack(spacing: 8) {
                    hint([KeyCap(label: "fn")], "mantén y habla; suelta para pegar")
                    hint([KeyCap(label: "fn"), KeyCap(label: "fn")], "doble toque: manos libres")
                    hint([KeyCap(label: "esc")], "cancela")
                    // Como en la guía: sin tecla fn también se puede dictar desde la píldora.
                    if idlePill {
                        Text("¿Tu teclado no tiene fn? Haz clic en la píldora de abajo.")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func hint(_ keys: [KeyCap], _ text: String) -> some View {
        HStack(spacing: 6) {
            ForEach(keys.indices, id: \.self) { keys[$0] }
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
    }
}

/// Avisos solo cuando algo necesita tu atención (permisos, Wispr Flow abierto, tecla 🌐…).
private struct SetupIssues: View {
    @ObservedObject var app = AppModel.shared
    @ObservedObject var llm = AppModel.shared.llm
    @ObservedObject var updater = Updater.shared

    private struct Issue {
        let text: String
        let button: String
        var color: Color = Theme.amber
        var disabled = false
        let action: () -> Void
    }

    var body: some View {
        let issues = list
        if !issues.isEmpty {
            Card(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(issues.enumerated()), id: \.offset) { index, issue in
                        if index > 0 { Hairline() }
                        HStack(spacing: 12) {
                            StatusDot(color: issue.color)
                            // La 🌐 del texto se dibuja con el símbolo «globe»: el emoji a color desentonaba.
                            let parts = issue.text.components(separatedBy: "🌐")
                            (parts.count == 2 ? Text("\(parts[0])\(Image(systemName: "globe"))\(parts[1])") : Text(issue.text))
                                .font(.system(size: 12)).foregroundStyle(Theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 10)
                            Button(issue.button, action: issue.action).buttonStyle(SecondaryButtonStyle())
                                .disabled(issue.disabled)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 11)
                    }
                }
            }
        }
    }

    private var list: [Issue] {
        var out: [Issue] = []
        if Paths.isDemo { return out }
        if let release = updater.latest {
            let text = updater.waitingToInstall ? "Susurro \(release.version) se actualiza al terminar la reunión."
                : updater.isBusyUpdating ? "Actualizando a Susurro \(release.version)… se vuelve a abrir sola."
                : "Susurro \(release.version) está lista. Un clic y se actualiza."
            out.append(Issue(text: text,
                             // Apagado mientras se actualiza, como en Ajustes y en la barra de menú.
                             button: "Actualizar", color: Theme.green, disabled: updater.isBusyUpdating,
                             action: { Task { await Updater.shared.install() } }))
        }
        if !app.micOK {
            out.append(Issue(text: "Susurro necesita el micrófono para escucharte.", button: "Permitir",
                             action: { AppModel.shared.requestMicrophone() }))
        }
        if !app.axOK {
            out.append(Issue(text: "Activa Susurro en Accesibilidad para usar la tecla fn y pegar el texto.",
                             // «Ajustes» es también una sección de Susurro: el botón dice adónde lleva.
                             button: "Abrir Accesibilidad", action: {
                                 AppModel.shared.requestAccessibility()   // vuelve a poner a Susurro en la lista
                                 AppModel.shared.openSettings("Privacy_Accessibility")
                             }))
        } else if !app.keysActive && !Paths.isDemo {
            out.append(Issue(text: "La tecla fn no está respondiendo. Si acabas de dar el permiso, reintenta.",
                             button: "Reintentar", action: { AppModel.shared.startKeysIfPossible() }))
        }
        if app.wisprRunning {
            out.append(Issue(text: "Wispr Flow también usa la tecla fn. Ciérralo para que no choquen.",
                             button: "Cerrar Wispr Flow", action: { AppModel.shared.quitWispr() }))
        }
        if app.fnKeyAction != 0 {
            // El nombre del ajuste tal como aparece en Ajustes del Sistema › Teclado (español latino).
            out.append(Issue(text: "En Teclado, pon «Presionar la tecla 🌐 para» en «No hacer nada», así fn solo dicta.",
                             button: "Abrir Teclado", action: { AppModel.shared.openKeyboardSettings() }))
        }
        if let fix = app.speechFix {
            out.append(Issue(text: app.speechStatus,
                             button: fix == .permission ? (app.speechNeedsSettings ? "Abrir Ajustes" : "Permitir") : fix == .retry ? "Reintentar" : "Abrir Teclado",
                             action: { AppModel.shared.fixSpeech() }))
        }
        if llm.status == .needsSetup {
            // Con dirección y modelo puestos, lo que falta es aceptar el envío a esa nube (no «configurar»).
            let host = RemoteLLM.awaitingConsentHost
            out.append(Issue(text: host.map { RemoteLLM.consentText($0) + "." } ?? "Elegiste usar tu propia IA, pero faltan el servidor y el modelo.",
                             button: host == nil ? "Configurar" : "Revisar",
                             action: {
                                 UserDefaults.standard.set(true, forKey: PrefKey.showAdvanced)
                                 Navigation.shared.pane = .settings
                             }))
        }
        if case .error(let message) = llm.status {
            out.append(Issue(text: message, button: "Reintentar", action: { Task { await AppModel.shared.llm.reload() } }))
        }
        return out
    }
}
