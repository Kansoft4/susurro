import Charts
import SwiftUI

/// Estadísticas: cuánto dictas, cuánto tiempo te ahorra, cuándo y dónde, y qué hace la IA por ti.
/// Todo sale de tus dictados en este Mac.
struct StatsView: View {
    @ObservedObject private var store = StatsStore.shared
    @ObservedObject private var app = AppModel.shared
    @ObservedObject private var meetingsStore = MeetingStore.shared
    @AppStorage("statsRange") private var range = 30   // 7, 30 o 0 (todo)

    var body: some View {
        let s = StatsSummary(stats: store.items, history: app.history, meetings: meetingsStore.meetings,
                             days: range == 0 ? nil : range)
        Page {
            HStack(alignment: .bottom) {
                PageHeader(title: "Estadísticas", subtitle: "Calculadas en tu Mac con tus dictados.")
                Spacer()
                Picker("", selection: $range) {
                    Text("7 días").tag(7)
                    Text("30 días").tag(30)
                    Text("Todo").tag(0)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if s.dictations == 0 {
                Card(padding: 34) {
                    VStack(spacing: 10) {
                        Image(systemName: "chart.bar.xaxis").font(.system(size: 30)).foregroundStyle(Theme.faint)
                        Text("Aún no hay dictados en este período").font(Theme.serif(20)).foregroundStyle(Theme.ink)
                        Text("Mantén fn y habla: aquí verás cuánto dictas, cuánto tiempo te ahorras y qué hace la IA por ti.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                HeroRow(s: s)
                WordsChart(s: s, range: range)
                HStack(alignment: .top, spacing: 14) {
                    HoursCard(s: s)
                    AppsCard(s: s)
                }
                AICard(s: s)
                RecordsCard(s: s)
                if s.topWords.count >= 5 { TopWordsCard(s: s) }
            }
        }
    }
}

// MARK: - Piezas

private func es(_ d: Double, _ digits: Int = 1) -> String {
    String(format: "%.\(digits)f", d).replacingOccurrences(of: ".", with: ",")
}

private func minutesText(_ m: Double) -> String {
    let total = Int(m.rounded())
    if total < 60 { return "\(total) min" }
    return total % 60 == 0 ? "\(total / 60) h" : "\(total / 60) h \(total % 60) min"
}

private struct HeroRow: View {
    let s: StatsSummary

    var body: some View {
        HStack(spacing: 12) {
            Hero(icon: "text.word.spacing", value: s.words.formatted(), label: "palabras dictadas",
                 note: "≈ \(max(1, Int((Double(s.words) / 250).rounded()))) páginas")
            Hero(icon: "clock", value: minutesText(s.savedMinutes), label: "ahorrados",
                 note: "frente a escribir a \(Int(StatsSummary.typingWPM)) ppm")
            Hero(icon: "gauge.with.needle", value: s.wpm.map { "\($0)" } ?? "—", label: "palabras por minuto",
                 note: s.wpm.map { "\(es(Double($0) / StatsSummary.typingWPM))× más rápido que escribir" } ?? "habla un poco más")
            Hero(icon: "flame", value: "\(s.streak)", label: s.streak == 1 ? "día seguido" : "días seguidos",
                 note: s.bestStreak > s.streak ? "tu récord: \(s.bestStreak)" : "¡es tu récord!")
        }
        .fixedSize(horizontal: false, vertical: true)   // las cuatro tarjetas a la misma altura
    }
}

private struct Hero: View {
    let icon: String
    let value: String
    let label: String
    let note: String

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.accent)
                Text(value).font(Theme.serif(28)).foregroundStyle(Theme.ink).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                Text(note).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(2)
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct CardTitle: View {
    let title: String
    var detail: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted) }
        }
    }
}

private struct WordsChart: View {
    let s: StatsSummary
    let range: Int

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                CardTitle(title: "Palabras por día",
                          detail: s.bestDay.map { "Tu mejor día: \($0.words.formatted()) palabras, el \($0.day.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "es"))))" })
                Chart(s.perDay, id: \.day) { point in
                    BarMark(x: .value("Día", point.day, unit: .day), y: .value("Palabras", point.words))
                        .foregroundStyle(Theme.brand)
                        .cornerRadius(3)
                }
                .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(Theme.line); AxisValueLabel() } }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: s.perDay.count > 40 ? 14 : s.perDay.count > 10 ? 5 : 1)) { _ in
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: "es")))
                    }
                }
                .frame(height: 170)
            }
        }
    }
}

private struct HoursCard: View {
    let s: StatsSummary

    private var peak: Int { s.perHour.indices.max { s.perHour[$0] < s.perHour[$1] } ?? 9 }

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                CardTitle(title: "¿A qué hora dictas?", detail: "Más activo entre las \(peak):00 y las \(peak + 1):00")
                Chart(Array(s.perHour.enumerated()), id: \.offset) { hour, words in
                    BarMark(x: .value("Hora", hour), y: .value("Palabras", words))
                        .foregroundStyle(hour == peak ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(Theme.accent.opacity(0.35)))
                        .cornerRadius(2)
                }
                .chartXScale(domain: 0...23)
                .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 23]) { v in AxisValueLabel { Text("\(v.as(Int.self) ?? 0) h") } } }
                .chartYAxis(.hidden)
                .frame(height: 120)
            }
        }
    }
}

private struct AppsCard: View {
    let s: StatsSummary

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                CardTitle(title: "¿Dónde dictas?", detail: s.appsTracked == 0 ? "Se empieza a registrar con tus próximos dictados" : nil)
                if s.appsTracked > 0 {
                    let top = Array(s.apps.prefix(5))
                    let maxCount = top.first?.count ?? 1
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(top, id: \.name) { item in
                            HStack(spacing: 10) {
                                Text(item.name).font(.system(size: 12.5)).foregroundStyle(Theme.ink)
                                    .frame(width: 92, alignment: .leading).lineLimit(1)
                                GeometryReader { geo in
                                    Capsule().fill(Theme.brand)
                                        .frame(width: max(6, geo.size.width * CGFloat(item.count) / CGFloat(maxCount)))
                                }
                                .frame(height: 8)
                                Text("\(Int((Double(item.count) / Double(s.appsTracked) * 100).rounded())) %")
                                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
                                    .frame(width: 38, alignment: .trailing)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 154, alignment: .topLeading)
        }
    }
}

private struct AICard: View {
    let s: StatsSummary

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                CardTitle(title: "Lo que hizo la IA por ti")
                HStack(alignment: .top, spacing: 0) {
                    Metric(value: "\(Int((s.aiShare * 100).rounded())) %", label: "de tus dictados los corrigió la IA")
                    Metric(value: s.fillersTotal.formatted(), label: "muletillas quitadas")
                    Metric(value: s.selfCorrections.formatted(), label: "veces que te corregiste al hablar y lo arregló")
                    Metric(value: s.latencyAI.map { "\(es($0, 2)) s" } ?? "—",
                           label: "hasta el texto con IA" + (s.latencyNoAI.map { " (\(es($0, 2)) s sin IA)" } ?? ""))
                }
                if !s.fillers.isEmpty {
                    HStack(spacing: 6) {
                        Text("Las que más dices:").font(.system(size: 12)).foregroundStyle(Theme.muted)
                        ForEach(s.fillers.prefix(5), id: \.word) { f in
                            Text("«\(f.word)» ×\(f.count)").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.ink)
                                .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Theme.hover))
                        }
                    }
                }
            }
        }
    }
}

private struct Metric: View {
    let value: String
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(Theme.serif(24)).foregroundStyle(Theme.ink).monospacedDigit()
            Text(label).font(.system(size: 11.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 12)
    }
}

private struct RecordsCard: View {
    let s: StatsSummary

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                CardTitle(title: "Récords y curiosidades")
                HStack(alignment: .top, spacing: 0) {
                    Metric(value: s.dictations.formatted(), label: "dictados")
                    Metric(value: "\(s.averageWords)", label: "palabras por dictado en promedio")
                    Metric(value: s.longest.formatted(), label: "palabras en tu dictado más largo")
                    Metric(value: minutesText(s.speakingMinutes), label: "hablando con Susurro")
                }
                if s.meetings > 0 {
                    Hairline()
                    HStack(alignment: .top, spacing: 0) {
                        Metric(value: "\(s.meetings)", label: s.meetings == 1 ? "reunión transcrita" : "reuniones transcritas")
                        Metric(value: minutesText(Double(s.meetingMinutes)), label: "de reuniones con resumen y tareas")
                        Metric(value: "≈ \(max(1, Int((Double(s.words) / 280).rounded())))", label: "correos de una pantalla, si los hubieras escrito")
                        Metric(value: "≈ \(max(1, Int((Double(s.words) / 40).rounded())))", label: "mensajes de WhatsApp")
                    }
                }
            }
        }
    }
}

private struct TopWordsCard: View {
    let s: StatsSummary

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                CardTitle(title: "Tus palabras más dichas", detail: "De tus últimos dictados, sin contar palabras comunes")
                FlowChips(items: s.topWords.map { "\($0.word) ×\($0.count)" })
            }
        }
    }
}

/// Fichas que saltan de línea cuando no caben.
private struct FlowChips: View {
    let items: [String]

    var body: some View {
        StatsFlow(spacing: 6) {
            ForEach(items, id: \.self) { t in
                Text(t).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Theme.hover))
                    .fixedSize()
            }
        }
    }
}

private struct StatsFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.items.isEmpty {
                rows.append(current)
                current = ([i], size.width, size.height)
            } else {
                current = (current.items + [i], needed, max(current.height, size.height))
            }
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}
