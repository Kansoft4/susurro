import AppKit
import SwiftUI

struct MeetingsView: View {
    @ObservedObject var nav = Navigation.shared
    @ObservedObject var store = MeetingStore.shared

    var body: some View {
        if let id = nav.openMeetingID, let doc = store.meetings.first(where: { $0.id == id }) {
            MeetingDetail(doc: doc)
        } else {
            MeetingList()
        }
    }
}

private struct MeetingList: View {
    @ObservedObject var meeting = AppModel.shared.meeting
    @ObservedObject var store = MeetingStore.shared

    var body: some View {
        Page {
            HStack(alignment: .bottom, spacing: 20) {
                PageHeader(title: "Reuniones",
                           subtitle: "Escucha tu voz y la de la llamada. Al terminar, un resumen con decisiones y tareas, hecho en tu Mac.")
                Spacer(minLength: 0)
                if !meeting.isRecording && !meeting.isFinishing {
                    Button { meeting.start() } label: {
                        Label("Escuchar reunión", systemImage: "waveform")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .fixedSize()
                }
            }
            if meeting.isRecording || meeting.isFinishing {
                RecordingCard()
            } else if let note = meeting.note {
                Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.amber)
            }
            if store.meetings.isEmpty {
                if !meeting.isRecording && !meeting.isFinishing { EmptyMeetings() }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    SectionLabel(text: "Guardadas")
                    VStack(spacing: 10) {
                        ForEach(store.meetings) { MeetingRow(doc: $0) }
                    }
                }
            }
        }
        .onAppear { store.reload() }
    }
}

private struct RecordingCard: View {
    @ObservedObject var meeting = AppModel.shared.meeting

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
                                .font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted)
                        }
                    }
                    Spacer()
                    if meeting.isRecording {
                        Button("Terminar y resumir") { Task { await meeting.stop() } }
                            .buttonStyle(PrimaryButtonStyle(tint: Theme.red))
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

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if meeting.segments.isEmpty && meeting.liveMe.isEmpty && meeting.liveOthers.isEmpty {
                        Text("Lo que se diga aparecerá aquí, frase por frase.")
                            .font(.system(size: 13)).foregroundStyle(Theme.faint)
                    }
                    ForEach(meeting.segments) { line($0.speaker, $0.text, live: false) }
                    if !meeting.liveOthers.isEmpty { line("Otros", meeting.liveOthers, live: true) }
                    if !meeting.liveMe.isEmpty { line("Yo", meeting.liveMe, live: true) }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: meeting.segments.count) { withAnimation { proxy.scrollTo("end") } }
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
    @State private var hovering = false

    var body: some View {
        Button { Navigation.shared.openMeetingID = doc.id } label: {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 1) {
                    Text(format("d")).font(Theme.serif(22)).foregroundStyle(Theme.ink)
                    Text(format("MMM").uppercased().replacingOccurrences(of: ".", with: ""))
                        .font(.system(size: 10, weight: .semibold)).kerning(0.6).foregroundStyle(Theme.muted)
                }
                .frame(width: 42)
                VStack(alignment: .leading, spacing: 5) {
                    Text(doc.title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    Text("\(format("HH:mm")) · \(doc.minutes) min").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    if !doc.snippet.isEmpty {
                        Text(doc.snippet).font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.faint).padding(.top, 6)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(hovering ? Theme.hover.opacity(0.45) : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 14))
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
                Text("Aún no hay reuniones").font(Theme.serif(20)).foregroundStyle(Theme.ink)
                Text("Funciona con Zoom, Meet, Teams o cualquier audio del Mac. Con audífonos queda más limpio.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct MeetingDetail: View {
    let doc: MeetingDoc
    @ObservedObject var meeting = AppModel.shared.meeting
    @State private var confirmDelete = false

    var body: some View {
        Page {
            Button { Navigation.shared.openMeetingID = nil } label: {
                Label("Reuniones", systemImage: "chevron.left").font(.system(size: 12.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.muted)

            VStack(alignment: .leading, spacing: 8) {
                Text(doc.title).font(Theme.serif(30)).foregroundStyle(Theme.ink)
                Text(meta).font(.system(size: 13)).foregroundStyle(Theme.muted)
            }

            HStack(spacing: 8) {
                Button { Paster.copy(doc.markdown) } label: { Label("Copiar todo", systemImage: "doc.on.doc") }
                Button { NSWorkspace.shared.open(doc.url) } label: { Label("Abrir .md", systemImage: "arrow.up.right.square") }
                Button { NSWorkspace.shared.activateFileViewerSelecting([doc.url]) } label: { Label("Finder", systemImage: "folder") }
                Button { Task { await meeting.resummarize(doc) } } label: {
                    if meeting.resummarizingID == doc.id {
                        HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Resumiendo…") }
                    } else {
                        Label("Rehacer resumen", systemImage: "sparkles")
                    }
                }
                .disabled(meeting.resummarizingID != nil || doc.transcript.isEmpty)
                Spacer()
                Button { confirmDelete = true } label: { Image(systemName: "trash") }.help("Mover a la Papelera")
            }
            .buttonStyle(SecondaryButtonStyle())

            if !doc.summary.isEmpty {
                Card(padding: 22) { SummaryView(markdown: doc.summary) }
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
                                        Text(line.time).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Theme.faint)
                                    }
                                    .frame(width: 60, alignment: .leading)
                                    Text(line.text).font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                                        .lineSpacing(2.5).textSelection(.enabled)
                                }
                            }
                        }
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

    private var meta: String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "es")
        df.dateFormat = "EEEE d 'de' MMMM, HH:mm"
        return "\(df.string(from: doc.date).capitalizedFirst) · \(doc.minutes) min"
    }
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
            Text(text).font(Theme.serif(16, .semibold)).foregroundStyle(Theme.ink).padding(.top, first ? 0 : 10)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Circle().fill(Theme.faint).frame(width: 4.5, height: 4.5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                paragraph(text)
            }
        case .task(let text, let done):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.accent)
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
