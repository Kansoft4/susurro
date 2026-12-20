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
                Picker("Período", selection: $range) {
                    Text("7 días").tag(7)
                    Text("30 días").tag(30)
                    Text("Todo").tag(0)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if s.dictations == 0 {
                Card(padding: 34) {
                    VStack(spacing: 10) {
                        // El mismo símbolo de contorno que Estadísticas en la barra lateral.
                        Image(systemName: "chart.bar").font(.system(size: 30)).foregroundStyle(Theme.faint)
                        Text(store.items.isEmpty ? "Aún no hay dictados" : "No dictaste en este período")
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                        Text("Mantén fn y habla: aquí verás cuánto dictas, cuánto tiempo te ahorras y qué hace la IA por ti.")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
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
                .fixedSize(horizontal: false, vertical: true)   // las dos tarjetas a la misma altura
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

/// "45 min", "2 h", "12 h 34 min" (también en Inicio).
func minutesText(_ m: Double) -> String {
    let total = Int(m.rounded())
    if total < 60 { return "\(total) min" }
    return total % 60 == 0 ? "\(total / 60) h" : "\(total / 60) h \(total % 60) min"
}

private struct HeroRow: View {
    let s: StatsSummary

    var body: some View {
        // Las cuatro cifras en una sola tarjeta, sin íconos, igual que RecordsCard.
        Card(padding: 18) {
            HStack(alignment: .top, spacing: 0) {
                Hero(value: s.words.formatted(.number.locale(Locale(identifier: "es"))), label: plural(s.words, "palabra dictada", "palabras dictadas"),
                     note: { let n = max(1, Int((Double(s.words) / 250).rounded())); return "≈ \(n) \(n == 1 ? "página" : "páginas")" }())
                Hero(value: minutesText(s.savedMinutes), label: "ahorrados",
                     note: "frente a escribir a \(Int(StatsSummary.typingWPM)) ppm")
                Hero(value: s.wpm.map { "\($0)" } ?? "—", label: "palabras por minuto",
                     // Bajo 1,15× diría «1,0× más rápido».
                     note: s.wpm.map { Double($0) >= StatsSummary.typingWPM * 1.15
                         ? "\(es(Double($0) / StatsSummary.typingWPM))× más rápido que escribir" : "contando las pausas al hablar" } ?? "habla un poco más")
                Hero(value: "\(s.streak)", label: s.streak == 1 ? "día seguido" : "días seguidos",
                     note: s.bestStreak > s.streak ? "tu récord: \(s.bestStreak)" : "¡es tu récord!")
            }
        }
    }
}

/// Una cifra con su etiqueta y una nota, dentro de la tarjeta de HeroRow.
private struct Hero: View {
    let value: String
    let label: String
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Alto propio: si no, en las columnas con nota de dos líneas el número se encogía por falta de
            // alto y quedaba más arriba y más chico que en las otras. Solo se achica si no cabe a lo ancho.
            Text(value).font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.ink).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.ink)
            Text(note).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 12)
    }
}

private struct CardTitle: View {
    let title: String
    var detail: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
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
                          detail: s.bestDay.map { "Tu mejor día: \($0.words.formatted(.number.locale(Locale(identifier: "es")))) \(plural($0.words, "palabra", "palabras")), el \($0.day.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "es"))))" })
                Chart(s.perDay, id: \.day) { point in
                    BarMark(x: .value("Día", point.day, unit: .day), y: .value("Palabras", point.words))
                        .foregroundStyle(Theme.brand)
                        .cornerRadius(3)
                }
                .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(Theme.line); AxisValueLabel() } }
                .chartXScale(range: .plotDimension(endPadding: 16))   // la última fecha no se sale de la tarjeta
                .chartXAxis {
                    // En períodos largos, pocas fechas repartidas: una cada 14 días se enciman desde ~6 meses.
                    AxisMarks(values: s.perDay.count > 40 ? AxisMarkValues.automatic(desiredCount: 6)
                                                          : .stride(by: .day, count: s.perDay.count > 10 ? 5 : 1)) { _ in
                        // Sin esto, la última fecha, pegada al borde derecho, salía cortada («13…»);
                        // cabe en el margen de la tarjeta y las fechas van separadas, así que no se enciman.
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: "es")),
                                       collisionResolution: .disabled)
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
    /// "la 1:00", "las 3:00", "las 0:00".
    static func hour(_ h: Int) -> String { h == 1 ? "la 1:00" : "las \(h):00" }

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                CardTitle(title: "¿A qué hora dictas?", detail: "Dictas más entre \(Self.hour(peak)) y \(Self.hour((peak + 1) % 24))")
                Chart(Array(s.perHour.enumerated()), id: \.offset) { hour, words in
                    BarMark(x: .value("Hora", hour), y: .value("Palabras", words))
                        .foregroundStyle(hour == peak ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(Theme.accent.opacity(0.35)))
                        .cornerRadius(2)
                }
                .chartXScale(domain: 0...23)
                .chartXAxis { AxisMarks(values: [0, 6, 12, 18]) { v in AxisValueLabel { Text("\(v.as(Int.self) ?? 0) h") } } }
                .chartYAxis(.hidden)
                .frame(height: 120)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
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
                                Text(item.name).font(.system(size: 12)).foregroundStyle(Theme.ink)
                                    .lineLimit(1).frame(width: 112, alignment: .leading).help(item.name)
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Theme.brand)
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct AICard: View {
    let s: StatsSummary

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                CardTitle(title: "Lo que hizo la IA por ti",
                          detail: s.aiShare == 0 ? "En este período ningún dictado pasó por la IA" : nil)
                HStack(alignment: .top, spacing: 0) {
                    Metric(value: "\(Int((s.aiShare * 100).rounded())) %", label: "dictados pulidos por la IA")
                    Metric(value: s.fillersTotal.formatted(.number.locale(Locale(identifier: "es"))), label: plural(s.fillersTotal, "muletilla quitada", "muletillas quitadas"))
                    Metric(value: s.selfCorrections.formatted(.number.locale(Locale(identifier: "es"))),
                           label: plural(s.selfCorrections, "autocorrección al hablar que aplicó", "autocorrecciones al hablar que aplicó"))
                    latency
                }
                if !s.fillers.isEmpty {
                    // Separadas por espacio, sin cápsula.
                    HStack(spacing: 12) {
                        Text("Las que más dices:").font(.system(size: 12)).foregroundStyle(Theme.muted)
                        ForEach(s.fillers.prefix(5), id: \.word) { f in
                            Text("«\(f.word)» ×\(f.count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                        }
                    }
                }
            }
        }
    }

    /// La espera hasta el texto. Con la IA apagada se muestra la de sin IA (antes quedaba «—» y el dato real escondido).
    private var latency: Metric {
        if let ai = s.latencyAI {
            return Metric(value: "\(es(ai, 2)) s",
                          label: "de espera hasta el texto, con IA" + (s.latencyNoAI.map { " (\(es($0, 2)) s sin IA)" } ?? ""))
        }
        if let noAI = s.latencyNoAI { return Metric(value: "\(es(noAI, 2)) s", label: "de espera hasta el texto, sin IA") }
        return Metric(value: "—", label: "de espera hasta el texto")
    }
}

/// Cifra secundaria (IA y Récords): más chica que Hero, para que solo la fila de resumen haga de titular.
private struct Metric: View {
    let value: String
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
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
                    Metric(value: s.dictations.formatted(.number.locale(Locale(identifier: "es"))), label: plural(s.dictations, "dictado", "dictados"))
                    Metric(value: "\(s.averageWords)",
                           label: plural(s.averageWords, "palabra por dictado en promedio", "palabras por dictado en promedio"))
                    Metric(value: s.longest.formatted(.number.locale(Locale(identifier: "es"))), label: plural(s.longest, "palabra en tu dictado más largo", "palabras en tu dictado más largo"))
                    Metric(value: minutesText(s.speakingMinutes), label: "hablando con Susurro")
                }
                if s.meetings > 0 {
                    Hairline()
                    HStack(alignment: .top, spacing: 0) {
                        Metric(value: "\(s.meetings)", label: s.meetings == 1 ? "reunión transcrita" : "reuniones transcritas")
                        Metric(value: minutesText(Double(s.meetingMinutes)), label: "de reuniones con resumen y tareas")
                        let mails = max(1, Int((Double(s.words) / 280).rounded())), chats = max(1, Int((Double(s.words) / 40).rounded()))
                        Metric(value: "≈ \(mails)", label: mails == 1 ? "correo de una pantalla, si lo hubieras escrito" : "correos de una pantalla, si los hubieras escrito")
                        Metric(value: "≈ \(chats)", label: chats == 1 ? "mensaje de WhatsApp" : "mensajes de WhatsApp")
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

/// Fichas que saltan de línea cuando no caben. Sin cápsula: las separa el espacio.
private struct FlowChips: View {
    let items: [String]

    var body: some View {
        StatsFlow(spacing: 14, rowSpacing: 4) {
            ForEach(items, id: \.self) { t in
                Text(t).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                    .fixedSize()
            }
        }
    }
}

private struct StatsFlow: Layout {
    var spacing: CGFloat = 6      // entre fichas de una misma línea
    var rowSpacing: CGFloat = 6   // entre líneas

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + rowSpacing * CGFloat(max(0, rows.count - 1)))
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
            y += row.height + rowSpacing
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
