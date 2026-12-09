import AppKit
import SwiftUI

struct HomeView: View {
    @ObservedObject var app = AppModel.shared
    @ObservedObject var models = AppModel.shared.llm.models
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue

    var body: some View {
        Page {
            SetupIssues()
            VStack(alignment: .leading, spacing: 9) {
                Text(greeting).font(Theme.serif(34)).foregroundStyle(Theme.ink)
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
            StatsRow(stats: app.stats)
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

    var body: some View {
        HStack(spacing: 12) {
            StatCard(icon: "text.word.spacing", value: stats.wordsWeek.formatted(), label: "palabras esta semana")
            StatCard(icon: "gauge.with.needle", value: stats.wpm.map { "\($0)" } ?? "—", label: "palabras por minuto")
            StatCard(icon: "clock", value: "\(stats.minutesSaved) min", label: "ahorrados vs. escribir")
        }
        .contentShape(Rectangle())
        .onTapGesture { Navigation.shared.pane = .stats }   // más detalle en Estadísticas
        .help("Ver todas las estadísticas")
    }
}

private struct StatCard: View {
    let icon: String
    let value: String
    let label: String

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.faint)
                Text(value).font(Theme.serif(26)).foregroundStyle(Theme.ink).monospacedDigit()
                Text(label).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        }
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
                        SectionLabel(text: group.title)
                        Card(padding: 0) {
                            VStack(spacing: 0) {
                                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 { Hairline() }
                                    HistoryRow(item: item)
                                }
                            }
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
            Text(item.date.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.faint)
                .frame(width: 64, alignment: .leading)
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
    var body: some View {
        Card(padding: 34) {
            VStack(spacing: 14) {
                LogoMark(size: 46)
                Text("Tus dictados aparecerán aquí").font(Theme.serif(20)).foregroundStyle(Theme.ink)
                VStack(spacing: 8) {
                    hint([KeyCap(label: "fn")], "mantén y habla; suelta para pegar")
                    hint([KeyCap(label: "fn"), KeyCap(label: "fn")], "doble toque: manos libres")
                    hint([KeyCap(label: "esc")], "cancela")
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func hint(_ keys: [KeyCap], _ text: String) -> some View {
        HStack(spacing: 6) {
            ForEach(keys.indices, id: \.self) { keys[$0] }
            Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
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
                            Text(issue.text).font(.system(size: 12.5)).foregroundStyle(Theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 10)
                            Button(issue.button, action: issue.action).buttonStyle(SecondaryButtonStyle())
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
            out.append(Issue(text: updater.isBusyUpdating ? "Actualizando a Susurro \(release.version)… se vuelve a abrir sola."
                                                          : "Susurro \(release.version) está lista. Un clic y se actualiza.",
                             button: "Actualizar", color: Theme.green, action: { Task { await Updater.shared.install() } }))
        }
        if !app.micOK {
            out.append(Issue(text: "Susurro necesita el micrófono para escucharte.", button: "Permitir",
                             action: { AppModel.shared.requestMicrophone() }))
        }
        if !app.axOK {
            out.append(Issue(text: "Activa Susurro en Accesibilidad para usar la tecla fn y pegar el texto.",
                             button: "Abrir Ajustes", action: { AppModel.shared.openSettings("Privacy_Accessibility") }))
        }
        if app.wisprRunning {
            out.append(Issue(text: "Wispr Flow también usa la tecla fn. Ciérralo para que no choquen.",
                             button: "Cerrar Wispr Flow", action: { AppModel.shared.quitWispr() }))
        }
        if app.fnKeyAction != 0 {
            out.append(Issue(text: "Pon «Al presionar 🌐» en «No hacer nada» para que fn no abra los emojis.",
                             button: "Abrir Teclado", action: { AppModel.shared.openKeyboardSettings() }))
        }
        if let fix = app.speechFix {
            out.append(Issue(text: app.speechStatus, button: fix == .permission ? "Permitir" : "Abrir Teclado",
                             action: { AppModel.shared.fixSpeech() }))
        }
        if llm.status == .needsSetup {
            out.append(Issue(text: "Elegiste usar tu propia IA, pero falta el servidor y el modelo.", button: "Configurar",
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
