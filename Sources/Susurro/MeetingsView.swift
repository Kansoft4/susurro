import AppKit
import SwiftUI

struct MeetingsView: View {
    @ObservedObject var nav = Navigation.shared
    @ObservedObject var store = MeetingStore.shared

    var body: some View {
        Group {
            if let id = nav.openMeetingID, let doc = store.meetings.first(where: { $0.id == id }) {
                MeetingDetail(doc: doc)
            } else {
                MeetingList()
            }
        }
        // Al volver de editar el .md se ve (y se copia o se resume) lo que está en el disco. Con la caché
        // por fecha solo se vuelve a leer lo que cambió.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.reload()
        }
    }
}

private struct MeetingList: View {
    @ObservedObject var meeting = AppModel.shared.meeting
    @ObservedObject var store = MeetingStore.shared
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue

    var body: some View {
        Page {
            HStack(alignment: .bottom, spacing: 20) {
                PageHeader(title: "Reuniones", subtitle: subtitle)
                Spacer(minLength: 0)
                if !meeting.isRecording && !meeting.isFinishing {
                    Button { meeting.start() } label: {
                        Label("Escuchar reunión", systemImage: "waveform")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .fixedSize()
                    .help("Atajo: ⌥M")
                }
            }
            if meeting.isRecording || meeting.isFinishing {
                RecordingCard()
            } else if let note = meeting.note {
                Text(note).font(.system(size: 12)).foregroundStyle(Theme.amber)
            }
            if store.meetings.isEmpty {
                if !meeting.isRecording && !meeting.isFinishing { EmptyMeetings() }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    SectionLabel(text: "Guardadas")
                    // Una sola tarjeta con líneas finas, como el historial de Inicio.
                    Card(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(store.meetings.enumerated()), id: \.element.id) { index, doc in
                                if index > 0 { Hairline() }
                                MeetingRow(doc: doc, summarizing: meeting.summarizingIDs.contains(doc.id),
                                           isFirst: index == 0, isLast: index == store.meetings.count - 1)
                            }
                        }
                        // Sin recortar el contenedor: cortaba el anillo de foco del teclado. Cada fila redondea su fondo.
                    }
                }
            }
        }
        .onAppear { store.reload() }
    }

    /// Solo promete lo que va a pasar: sin IA no hay resumen, y «en tu Mac» solo si no sale del Mac.
    private var subtitle: String {
        switch Engine(rawValue: engine) ?? .local {
        case .off: return "Escucha tu voz y la de la llamada, y guarda la transcripción en tu Mac."
        case .remote: return "Escucha tu voz y la de la llamada. Al terminar, hace un resumen con decisiones y tareas."
        case .local, .apple: return "Escucha tu voz y la de la llamada. Al terminar, hace en tu Mac un resumen con decisiones y tareas."
        }
    }
}

private struct RecordingCard: View {
    @ObservedObject var meeting = AppModel.shared.meeting
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    if meeting.isFinishing { ProgressView().controlSize(.small) } else { PulsingDot() }
                    Text(meeting.isFinishing ? (meeting.note ?? "Terminando…") : "Escuchando la reunión")
                        .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
                    if meeting.isRecording, let start = meeting.startedAt {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(MeetingController.timestamp(context.date.timeIntervalSince(start)))
                                .font(.system(size: 13.5).monospacedDigit()).foregroundStyle(Theme.muted)
                        }
                    }
                    Spacer()
                    if meeting.isRecording {
                        // Sin IA no hay resumen: el botón no lo promete.
                        Button(engine == Engine.off.rawValue ? "Terminar" : "Terminar y resumir") { Task { await meeting.stop() } }
                            .buttonStyle(PrimaryButtonStyle(tint: Theme.red))
                    }
                }
                // Los avisos de la grabación (sin micrófono, sin audio de la llamada, la voz fallando) se ven
                // mientras grabas; antes solo aparecían al terminar, o nunca.
                if meeting.isRecording, let note = meeting.note {
                    Text(note).font(.system(size: 12)).foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if meeting.isRecording, meeting.systemAudioSilent {
                    HStack(spacing: 12) {
                        Text("No llega el audio de la llamada: falta el permiso de audio del sistema.")
                            .font(.system(size: 12)).foregroundStyle(Theme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Abrir Ajustes del Sistema") { AppModel.shared.openSettings("Privacy_AudioCapture") }
                            .buttonStyle(SecondaryButtonStyle())
                            .fixedSize()
                    }
                }
                if meeting.isRecording {
                    LiveTranscript(meeting: meeting).frame(height: 250)
                }
            }
        }
    }
}

private struct LiveTranscript: View {
    @ObservedObject var meeting: MeetingController
    /// ¿Se ve el final? Si subiste a releer algo, lo nuevo no te devuelve abajo.
    @State private var following = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if meeting.segments.isEmpty && meeting.liveMe.isEmpty && meeting.liveOthers.isEmpty {
                        Text("Lo que se diga aparecerá aquí, frase por frase.")
                            .font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                    }
                    ForEach(meeting.segments) { line($0.speaker, $0.text, live: false) }
                    if !meeting.liveOthers.isEmpty { line("Otros", meeting.liveOthers, live: true) }
                    if !meeting.liveMe.isEmpty { line("Yo", meeting.liveMe, live: true) }
                    // Con algo de alto: en un LazyVStack aparece y desaparece al entrar y salir de la vista.
                    Color.clear.frame(height: 24).id("end")
                        .onAppear { following = true }
                        .onDisappear { following = false }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: meeting.segments.count) { if following { withAnimation { proxy.scrollTo("end") } } }
            // En macOS 14 y 15 lo provisional crece hasta un tramo entero: también se sigue.
            .onChange(of: meeting.liveMe.count + meeting.liveOthers.count) { if following { proxy.scrollTo("end") } }
        }
    }

    private func line(_ speaker: String, _ text: String, live: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            SpeakerChip(speaker: speaker).frame(width: 52, alignment: .leading)
            Text(text).font(.system(size: 13.5)).foregroundStyle(Theme.ink).lineSpacing(2)
        }
        .opacity(live ? 0.5 : 1)
    }
}

private struct MeetingRow: View {
    let doc: MeetingDoc
    var summarizing = false
    var isFirst = false
    var isLast = false
    @State private var hovering = false

    var body: some View {
        Button { Navigation.shared.openMeetingID = doc.id } label: {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 1) {
                    // Regular y en gris como el mes: el título es lo único fuerte de la fila.
                    Text(format("d")).font(.system(size: 15)).monospacedDigit().foregroundStyle(Theme.muted)
                    Text(format("MMM").replacingOccurrences(of: ".", with: ""))
                        .font(.system(size: 11)).foregroundStyle(Theme.muted)
                    // De otro año: si no, el 13 de diciembre de 2025 y el de 2026 se veían iguales.
                    if doc.isOtherYear {
                        Text(format("yyyy")).font(.system(size: 11)).foregroundStyle(Theme.muted)
                    }
                }
                .frame(width: 42)
                VStack(alignment: .leading, spacing: 5) {
                    Text(doc.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    // Sin «· 0 min» en un .md sin duración (viejo o hecho a mano).
                    Text(doc.minutes > 0 ? "\(format("HH:mm")) · \(doc.minutes) min" : format("HH:mm"))
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    if summarizing {
                        Text("Haciendo el resumen…").font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                    } else if !doc.snippet.isEmpty {
                        Text(doc.snippet).font(.system(size: 13.5)).foregroundStyle(Theme.muted).lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.faint).padding(.top, 6)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            // El mismo fondo bajo el mouse que las filas del historial; la tarjeta la pone la lista.
            // Es un botón: el hover tiene que notarse (también en oscuro). Las esquinas siguen a las de la tarjeta.
            .background(UnevenRoundedRectangle(topLeadingRadius: isFirst ? 14 : 0, bottomLeadingRadius: isLast ? 14 : 0,
                                               bottomTrailingRadius: isLast ? 14 : 0, topTrailingRadius: isFirst ? 14 : 0,
                                               style: .continuous)
                .fill(hovering ? Theme.hover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private func format(_ pattern: String) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "es")
        df.dateFormat = pattern
        return df.string(from: doc.date)
    }
}

private struct EmptyMeetings: View {
    var body: some View {
        Card(padding: 34) {
            VStack(spacing: 12) {
                Image(systemName: "person.2.wave.2").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.faint)
                Text("Aún no hay reuniones").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                Text("Funciona con Zoom, Meet, Teams o cualquier audio del Mac. Con audífonos, la transcripción sale más limpia.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct MeetingDetail: View {
    let doc: MeetingDoc
    @ObservedObject var meeting = AppModel.shared.meeting
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue
    @State private var confirmDelete = false
    @State private var copied = false

    private var summarizing: Bool { meeting.summarizingIDs.contains(doc.id) }
    private var aiOff: Bool { engine == Engine.off.rawValue }

    var body: some View {
        Page {
            Button { Navigation.shared.openMeetingID = nil } label: {
                Label("Reuniones", systemImage: "chevron.left").font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.muted)

            VStack(alignment: .leading, spacing: 8) {
                Text(doc.title).font(.system(size: 27, weight: .bold)).kerning(-0.4).foregroundStyle(Theme.ink)
                Text(meta).font(.system(size: 13.5)).foregroundStyle(Theme.muted)
            }

            // En una línea si cabe; con la ventana en su ancho mínimo (880 pt), en dos (si no, los textos se partían).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { fileActions; summaryAction; Spacer(minLength: 8); trashAction }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { fileActions }
                    HStack(spacing: 8) { summaryAction; Spacer(minLength: 8); trashAction }
                }
            }
            .buttonStyle(SecondaryButtonStyle())

            // Qué está pasando con el resumen, o por qué no salió (antes fallaba en silencio).
            if summarizing {
                Text(meeting.summarizingText).font(.system(size: 12)).foregroundStyle(Theme.muted)
            } else if let problem = meeting.summaryProblem[doc.id] {
                Text(problem).font(.system(size: 12)).foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !doc.summary.isEmpty {
                // Sin tarjeta, alineado con el título y a un ancho de lectura (unos 80 caracteres por línea).
                SummaryView(markdown: doc.summary).frame(maxWidth: 520, alignment: .leading)
            }

            if !doc.transcript.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    SectionLabel(text: "Transcripción")
                    Card(padding: 20) {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(Array(doc.transcript.enumerated()), id: \.offset) { _, line in
                                HStack(alignment: .firstTextBaseline, spacing: 14) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        SpeakerChip(speaker: line.speaker)
                                        Text(line.time).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
                                    }
                                    .frame(width: 60, alignment: .leading)
                                    Text(line.text).font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                                        .lineSpacing(2.5).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            } else if doc.summary.isEmpty {
                // Sin nada que la app sepa mostrar: se dice, y un .md hecho a mano se ve tal cual.
                Text("Esta reunión no tiene transcripción.").font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                if !looseText.isEmpty {
                    Card(padding: 20) {
                        Text(looseText).font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                            .lineSpacing(2.5).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .confirmationDialog("¿Mover esta reunión a la Papelera?", isPresented: $confirmDelete) {
            Button("Mover a la Papelera", role: .destructive) {
                MeetingStore.shared.delete(doc)
                Navigation.shared.openMeetingID = nil
            }
        }
    }

    /// Lo que está en el disco ahora (si lo editaste, tu versión) y una confirmación visible.
    @ViewBuilder private var fileActions: some View {
        Button { copyAll() } label: { Text(copied ? "Copiado" : "Copiar todo") }
        Button { NSWorkspace.shared.open(doc.url) } label: { Text("Abrir archivo") }
        Button { NSWorkspace.shared.activateFileViewerSelecting([doc.url]) } label: { Text("Mostrar en Finder") }
    }

    private var summaryAction: some View {
        Button { Task { await meeting.resummarize(doc) } } label: {
            if summarizing {
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(doc.summary.isEmpty ? "Hacer resumen" : "Rehacer resumen") }
            } else {
                Text(doc.summary.isEmpty ? "Hacer resumen" : "Rehacer resumen")
            }
        }
        .disabled(summarizing || doc.transcript.isEmpty || aiOff)
        .help(summaryHelp)
    }

    // Mientras resume no: el resumen la volvía a crear al terminar.
    private var trashAction: some View {
        Button { confirmDelete = true } label: { Image(systemName: "trash") }
            .help("Mover a la Papelera")
            .accessibilityLabel("Mover a la Papelera")
            .disabled(summarizing)
    }

    private func copyAll() {
        Paster.copy((try? String(contentsOf: doc.url, encoding: .utf8)) ?? doc.markdown)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private var summaryHelp: String {
        if aiOff { return "La IA está apagada. Enciéndela en Ajustes." }
        if doc.transcript.isEmpty { return "No hay transcripción para resumir" }
        return "Hace el título y el resumen con la IA. Lo que escribiste a mano en el archivo se queda."
    }

    /// El texto del .md sin el título ni la línea de fecha (lo que escribe la app).
    private var looseText: String {
        var lines = doc.markdown.components(separatedBy: "\n")
        if let title = lines.firstIndex(where: { $0.hasPrefix("# ") }) { lines.remove(at: title) }
        return lines.filter { line in
            let t = line.trimmed
            return !t.hasPrefix("Fecha:") && t != "## Resumen" && t != "## Transcripción"
        }
        .joined(separator: "\n")
        .trimmed
    }

    private var meta: String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "es")
        df.dateFormat = doc.isOtherYear ? "EEEE d 'de' MMMM 'de' yyyy, HH:mm" : "EEEE d 'de' MMMM, HH:mm"
        let date = df.string(from: doc.date).capitalizedFirst
        return doc.minutes > 0 ? "\(date) · \(doc.minutes) min" : date
    }
}

private extension MeetingDoc {
    /// De otro año que el actual: entonces la fecha lleva el año.
    var isOtherYear: Bool { !Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) }
}

/// Muestra el resumen en Markdown con estilo propio: títulos, viñetas y casillas de tareas.
struct SummaryView: View {
    let markdown: String

    private enum Block {
        case heading(String), bullet(String), task(String, Bool), text(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(for: block, first: index == 0)
            }
        }
    }

    private var blocks: [Block] {
        markdown.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return nil }
            if line.hasPrefix("#") { return .heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)) }
            if line.hasPrefix("- [ ] ") { return .task(String(line.dropFirst(6)), false) }
            if line.lowercased().hasPrefix("- [x] ") { return .task(String(line.dropFirst(6)), true) }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { return .bullet(String(line.dropFirst(2))) }
            return .text(line)
        }
    }

    @ViewBuilder private func view(for block: Block, first: Bool) -> some View {
        switch block {
        case .heading(let text):
            Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink).padding(.top, first ? 0 : 10)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Circle().fill(Theme.faint).frame(width: 4.5, height: 4.5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                paragraph(text)
            }
        case .task(let text, let done):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)   // muted y no faint: un gráfico necesita 3:1
                paragraph(text)
            }
        case .text(let text):
            paragraph(text)
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text((try? AttributedString(markdown: text)) ?? AttributedString(text))
            .font(.system(size: 13.5))
            .foregroundStyle(Theme.ink)
            .lineSpacing(2.5)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
