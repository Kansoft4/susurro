import AppKit

/// Modo reunión: transcribe tu micrófono ("Yo") y el audio de la llamada ("Otros"), guarda un .md
/// en ~/Library/Application Support/Susurro/Reuniones y al terminar agrega título y resumen hechos en tu Mac.
@MainActor
final class MeetingController: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var isFinishing = false
    @Published private(set) var startedAt: Date?
    @Published private(set) var segments: [Segment] = []
    @Published private(set) var liveMe = ""
    @Published private(set) var liveOthers = ""
    @Published private(set) var note: String?
    @Published private(set) var resummarizingID: String?

    private let llm: LLMService
    private var mic: MicCapture?
    private var tap: SystemAudioTap?
    private var me: SpeechSession?
    private var others: SpeechSession?
    private var meFinals: [Segment] = []
    private var othersFinals: [Segment] = []
    private var fileURL: URL?
    private var autosave: Timer?
    private var summary: String?
    private var title: String?
    private var endedAt: Date?

    init(llm: LLMService) { self.llm = llm }

    func start() {
        guard !isRecording, !isFinishing else { return }
        guard AppModel.shared.micOK else { note = "Falta el permiso de micrófono"; return }
        let locale = Locale(identifier: Prefs.locale)
        let me = SpeechSession(locale: locale, speaker: "Yo")
        let others = SpeechSession(locale: locale, speaker: "Otros")
        me.onChange = { [weak self] finals, live in
            self?.meFinals = finals; self?.liveMe = live; self?.merge()
        }
        others.onChange = { [weak self] finals, live in
            self?.othersFinals = finals; self?.liveOthers = live; self?.merge()
        }

        let mic = MicCapture()
        mic.onBuffer = { [weak me] b in me?.feed(b) }
        let meLevel = LevelRelay { HUD.shared.pushMeeting(level: $0, other: false) }
        mic.onLevel = { meLevel.feed($0) }
        mic.onError = { [weak self] _ in self?.note = "No pude abrir el micrófono: solo se transcribirá el audio de la llamada." }
        mic.start()

        note = nil
        let tap = SystemAudioTap()
        let othersLevel = LevelRelay { HUD.shared.pushMeeting(level: $0, other: true) }
        tap.onBuffer = { [weak others] b in
            others?.feed(b)
            othersLevel.feed(MicCapture.level(b))
        }
        do { try tap.start() } catch {
            note = "Solo se transcribirá tu micrófono. \(error.localizedDescription)"
        }

        me.begin(vocabulary: Prefs.vocabulary)
        others.begin(vocabulary: Prefs.vocabulary)
        self.me = me; self.others = others; self.mic = mic; self.tap = tap
        meFinals = []; othersFinals = []; segments = []
        summary = nil; title = nil; endedAt = nil
        startedAt = Date()
        isRecording = true
        HUD.shared.setMeetingActive(true)
        HUD.shared.flash("Escuchando la reunión")

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH.mm"
        fileURL = Paths.meetings.appending(path: "\(df.string(from: Date())) Reunión.md")
        autosave = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.writeFile() }
        }
    }

    func stop(summarize: Bool = true) async {
        guard isRecording else { return }
        isRecording = false
        isFinishing = true
        endedAt = Date()
        HUD.shared.setMeetingActive(false)
        if summarize { HUD.shared.flash("Reunión guardada · resumiendo") }
        autosave?.invalidate()
        mic?.stop(); tap?.stop()
        mic = nil; tap = nil
        note = "Terminando la transcripción…"
        if let me { meFinals = await me.finish() }
        if let others { othersFinals = await others.finish() }
        me = nil; others = nil
        liveMe = ""; liveOthers = ""
        merge()
        writeFile()
        var summarySeconds: Double?
        if summarize, !segments.isEmpty {
            note = "Haciendo el resumen con IA local…"
            let t0 = Date()
            summary = await llm.summarize(transcriptForAI())
            summarySeconds = Date().timeIntervalSince(t0)
            if let summary {
                note = "Poniéndole título…"
                title = await llm.meetingTitle(from: summary)
            }
            writeFile()
        }
        isFinishing = false
        note = nil
        var fields: [String: Any] = [
            "minutes": (endedAt ?? Date()).timeIntervalSince(startedAt ?? Date()) / 60,
            "segments_me": meFinals.count, "segments_others": othersFinals.count,
            "words": segments.reduce(0) { $0 + TextUtil.words($1.text).count },
            "summarized": summary != nil, "model": llm.activeModelName,
        ]
        if let summarySeconds { fields["summary_s"] = summarySeconds }
        Metrics.log("meeting", fields)
        MeetingStore.shared.reload()
        if summarize, let fileURL, !segments.isEmpty {
            Navigation.shared.openMeetingID = fileURL.deletingPathExtension().lastPathComponent
            Navigation.shared.pane = .meetings
        }
    }

    /// Vuelve a hacer título y resumen de una reunión guardada (por ejemplo, tras cambiar de modelo).
    func resummarize(_ doc: MeetingDoc) async {
        guard resummarizingID == nil, !doc.transcript.isEmpty else { return }
        resummarizingID = doc.id
        defer { resummarizingID = nil }
        let text = doc.transcript.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
        guard let summary = await llm.summarize(text) else { return }
        let title = await llm.meetingTitle(from: summary) ?? doc.title
        let full = DateFormatter()
        full.locale = Locale(identifier: "es")
        full.dateFormat = "d 'de' MMMM 'de' yyyy, HH:mm"
        var md = "# \(title)\n\nFecha: \(full.string(from: doc.date)) · Duración: \(doc.minutes) min · Transcrito en tu Mac con Susurro\n\n"
        md += "## Resumen\n\n\(summary.trimmed)\n\n## Transcripción\n\n"
        for line in doc.transcript { md += "**[\(line.time)] \(line.speaker):** \(line.text)\n\n" }
        try? md.write(to: doc.url, atomically: true, encoding: .utf8)
        MeetingStore.shared.reload()
    }

    private func merge() {
        segments = (meFinals + othersFinals).sorted { $0.start < $1.start }
    }

    /// Une frases seguidas de la misma persona en un solo párrafo.
    private var paragraphs: [Segment] {
        var out: [Segment] = []
        for s in segments {
            if var last = out.last, last.speaker == s.speaker {
                last.text += " " + s.text
                out[out.count - 1] = last
            } else {
                out.append(s)
            }
        }
        return out
    }

    private func transcriptForAI() -> String {
        paragraphs.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
    }

    private func writeFile() {
        guard let fileURL, let startedAt else { return }
        let es = Locale(identifier: "es")
        let full = DateFormatter(); full.locale = es; full.dateFormat = "d 'de' MMMM 'de' yyyy, HH:mm"
        let short = DateFormatter(); short.locale = es; short.dateFormat = "d 'de' MMMM"
        let minutes = max(1, Int(((endedAt ?? Date()).timeIntervalSince(startedAt) / 60).rounded()))
        var md = "# \(title ?? "Reunión del \(short.string(from: startedAt))")\n\n"
        md += "Fecha: \(full.string(from: startedAt)) · Duración: \(minutes) min · Transcrito en tu Mac con Susurro\n\n"
        if let summary { md += "## Resumen\n\n\(summary.trimmed)\n\n" }
        md += "## Transcripción\n\n"
        for p in paragraphs {
            md += "**[\(Self.timestamp(p.start))] \(p.speaker):** \(p.text)\n\n"
        }
        try? md.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    static func timestamp(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }
}

/// Lista de reuniones guardadas, para la interfaz.
@MainActor
final class MeetingStore: ObservableObject {
    static let shared = MeetingStore()
    @Published private(set) var meetings: [MeetingDoc] = []

    func reload() { meetings = MeetingDoc.all() }

    func delete(_ doc: MeetingDoc) {
        try? FileManager.default.trashItem(at: doc.url, resultingItemURL: nil)
        reload()
    }
}
