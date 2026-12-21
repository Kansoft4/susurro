import AppKit

/// Modo reunión: transcribe tu micrófono ("Yo") y el audio de la llamada ("Otros"), guarda un .md
/// en ~/Library/Application Support/Susurro/Reuniones y al terminar agrega título y resumen.
@MainActor
final class MeetingController: ObservableObject {
    @Published private(set) var isRecording = false
    /// Solo mientras se termina la transcripción (segundos). El resumen va aparte y puede tardar minutos:
    /// mientras tanto ya se puede empezar otra reunión.
    @Published private(set) var isFinishing = false
    @Published private(set) var startedAt: Date?
    @Published private(set) var segments: [Segment] = []
    @Published private(set) var liveMe = ""
    @Published private(set) var liveOthers = ""
    @Published private(set) var note: String?
    /// Reuniones (por id) cuyo resumen se está haciendo: al terminar o con «Rehacer resumen».
    @Published private(set) var summarizingIDs: Set<String> = []
    /// Por qué no salió el resumen de una reunión (por id); se muestra en su detalle.
    @Published private(set) var summaryProblem: [String: String] = [:]
    /// El audio de la llamada solo trae silencio mientras otra app suena: casi siempre falta el permiso de
    /// grabar el audio del sistema (macOS no da error, entrega ceros).
    @Published private(set) var systemAudioSilent = false
    private static let blockedNote = "No llega el audio de la llamada. Permite a Susurro en Ajustes del Sistema › Privacidad y seguridad › Grabación de pantalla y audio del sistema."

    private let llm: LLMService
    private var mic: MicCapture?
    private var tap: SystemAudioTap?
    private var warnedSpeech = false
    private var me: SpeechSession?
    private var others: SpeechSession?
    private var meFinals: [Segment] = []
    private var othersFinals: [Segment] = []
    private var mergedCount = 0
    private var fileURL: URL?
    private var autosave: Timer?
    private var endedAt: Date?
    /// La reunión a la que se refiere `note` cuando dice que no salió su resumen (se borra si luego sale).
    private var noteSummaryID: String?

    init(llm: LLMService) { self.llm = llm }

    /// La reunión que se graba o se termina ahora. No sale en «Guardadas» hasta quedar completa: el
    /// autoguardado la reescribe cada 15 s y un «Rehacer resumen» o la Papelera ahí se perdían.
    var activeID: String? {
        (isRecording || isFinishing) ? fileURL?.deletingPathExtension().lastPathComponent : nil
    }

    /// Qué se dice mientras resume: «en tu Mac» solo si de verdad no sale del Mac.
    var summarizingText: String {
        switch Prefs.engine {
        case .local, .apple: return "Haciendo el resumen en tu Mac…"
        case .remote:
            if let c = RemoteLLM.config, RemoteLLM.isCloud(c.baseURL) {
                return "Haciendo el resumen con \(c.baseURL.host ?? "tu servidor")…"
            }
            return "Haciendo el resumen…"
        case .off: return "Haciendo el resumen…"
        }
    }

    func start() {
        guard !isRecording, !isFinishing else { return }
        guard AppModel.shared.micOK else {
            note = "Falta el permiso de micrófono"
            // Con ⌥M y la ventana cerrada, la nota no se ve. Mientras dictas no tapa la píldora.
            HUD.shared.flash("Falta el permiso de micrófono", ifIdle: true)
            return
        }
        // Sin reconocimiento de voz listo, la reunión se guardaba vacía después de una hora.
        guard AppModel.shared.speechReady else {
            note = "Aún no puedo escuchar la reunión. \(AppModel.shared.speechStatus)"
            HUD.shared.flash(AppModel.shared.speechFix != nil ? "La voz no está lista · revisa Inicio" : "Preparando la voz · vuelve a intentarlo", ifIdle: true)
            return
        }
        let locale = Locale(identifier: Prefs.locale)
        let me = SpeechSession(locale: locale, speaker: "Yo")
        let others = SpeechSession(locale: locale, speaker: "Otros")
        // Solo cuentan los avisos de las sesiones de esta reunión: uno tardío de la anterior (que pudo
        // quedar colgada) no se cuela en la nueva.
        me.onChange = { [weak self, weak me] finals, live in
            guard let self, let me, self.me === me else { return }
            self.meFinals = finals; self.liveMe = live; self.merge()
        }
        others.onChange = { [weak self, weak others] finals, live in
            guard let self, let others, self.others === others else { return }
            self.othersFinals = finals; self.liveOthers = live; self.merge()
        }

        note = nil
        noteSummaryID = nil
        warnedSpeech = false
        systemAudioSilent = false
        let mic = MicCapture()
        mic.onBuffer = { [weak me] b in me?.feed(b) }
        let meLevel = LevelRelay { HUD.shared.pushMeeting(level: $0, other: false) }
        mic.onLevel = { meLevel.feed($0) }
        mic.onError = { [weak self, weak mic] error in
            guard let self, let mic, self.mic === mic else { return }
            let none = Microphone.isNoMicrophone(error)
            self.note = none ? "No hay ningún micrófono conectado: solo se transcribirá el audio de la llamada."
                             : "No pude abrir el micrófono: solo se transcribirá el audio de la llamada."
            HUD.shared.flash(none ? "No hay ningún micrófono conectado" : "No pude abrir el micrófono", ifIdle: true)
        }
        mic.start()

        let tap = SystemAudioTap()
        let othersLevel = LevelRelay { HUD.shared.pushMeeting(level: $0, other: true) }
        tap.onBuffer = { [weak others] b in
            others?.feed(b)
            othersLevel.feed(MicCapture.level(b))
        }
        var tapStarted = true
        do { try tap.start() } catch {
            tapStarted = false
            // Sin jerga ni códigos en pantalla: el detalle de Core Audio va al registro.
            note = "No llega el audio de la llamada: solo se transcribirá tu micrófono. Revisa Ajustes › Permisos › Audio de las llamadas."
            Metrics.log("meeting_tap_error", ["error": error.localizedDescription])
        }

        // Sin esperar descargas: la voz la prepara AppModel (start ya exige speechReady).
        me.begin(vocabulary: Prefs.vocabulary, install: false)
        others.begin(vocabulary: Prefs.vocabulary, install: false)
        self.me = me; self.others = others; self.mic = mic; self.tap = tap
        meFinals = []; othersFinals = []; segments = []; mergedCount = 0
        liveMe = ""; liveOthers = ""
        endedAt = nil
        startedAt = Date()
        isRecording = true
        // Venga de donde venga (menú, ⌥M, píldora), la tarjeta de grabación queda a la vista y no el
        // detalle de una reunión vieja.
        Navigation.shared.openMeetingID = nil
        HUD.shared.setMeetingActive(true)
        HUD.shared.flash(tapStarted ? "Escuchando la reunión" : "Escuchando solo tu micrófono", ifIdle: true)

        // Una sola lectura de la hora: dos podían caer en minutos distintos.
        let stamp = MeetingDoc.idFormatter.string(from: Date())
        // Dos reuniones en el mismo minuto no comparten archivo (la segunda borraba la primera).
        var url = Paths.meetings.appending(path: "\(stamp) Reunión.md")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = Paths.meetings.appending(path: "\(stamp) Reunión \(n).md")
            n += 1
        }
        fileURL = url
        autosave = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    /// Cada 15 s: guarda lo que va y revisa que se esté escuchando todo (antes los problemas se
    /// sabían recién al terminar, una hora después).
    private func tick() {
        guard isRecording else { return }
        writeFile()
        if !warnedSpeech, let e = me?.error ?? others?.error {
            warnedSpeech = true
            note = "No puedo transcribir \(me?.error != nil ? "tu voz" : "la llamada"): \(e.localizedDescription)"
            HUD.shared.flash("No puedo transcribir la reunión", ifIdle: true)
        }
        checkCallAudio()
    }

    /// Sin el permiso de grabar el audio del sistema, «Otros» salía vacío toda la reunión sin ninguna pista.
    /// Pasado un minuto se avisa si por el tap solo llegan ceros mientras otra app suena (lo mide
    /// SystemAudioTap.looksBlocked); el aviso se quita solo si después llega audio. Se pregunta en cada
    /// revisión, también el primer minuto: así queda anotado si la llamada sonaba y luego se calló.
    private func checkCallAudio() {
        guard let tap, let startedAt else { return }
        let blocked = tap.looksBlocked && Date().timeIntervalSince(startedAt) > 60
        guard blocked != systemAudioSilent else { return }
        systemAudioSilent = blocked
        if blocked { HUD.shared.flash("No llega el audio de la llamada", ifIdle: true) }
    }

    func stop(summarize: Bool = true) async {
        guard isRecording else { return }
        isRecording = false
        isFinishing = true
        endedAt = Date()
        systemAudioSilent = false
        HUD.shared.setMeetingActive(false)
        autosave?.invalidate(); autosave = nil
        // Antes de cerrar el tap: si la llamada nunca se oyó, la nota final dice por qué.
        let blocked = tap?.looksBlocked ?? false
        mic?.stop(); tap?.stop()
        mic = nil; tap = nil

        // Lo provisional se guarda ya, antes de esperar al reconocedor: con ⌘Q hay 8 s para salir y
        // terminar las sesiones de voz puede tardar más. Así el final de la reunión no se pierde.
        let end = (segments.last?.start ?? 0) + 1
        if !liveOthers.trimmed.isEmpty { segments.append(Segment(speaker: "Otros", start: end, text: liveOthers.trimmed)) }
        if !liveMe.trimmed.isEmpty { segments.append(Segment(speaker: "Yo", start: end + 0.5, text: liveMe.trimmed)) }
        let savedEarly = writeFile()
        if summarize {
            let message = !savedEarly ? "No pude guardar la reunión"
                : Prefs.engine == .off ? "Reunión guardada" : "Reunión guardada · haciendo el resumen"
            HUD.shared.flash(message, ifIdle: true)
        }
        note = "Terminando la transcripción…"

        // Las dos sesiones terminan a la vez y con plazo: si una no vuelve, la reunión igual se cierra con
        // lo que ya llegó (antes se quedaba «Terminando…» para siempre y no se podía empezar otra).
        let a = me, b = others
        let finished = await Deadline.within(seconds: 10) { () async -> ([Segment], [Segment]) in
            async let mine = MeetingController.finishing(a)
            async let theirs = MeetingController.finishing(b)
            return await (mine, theirs)
        }
        let speechError = a?.error ?? b?.error
        if let finished {
            meFinals = finished.0; othersFinals = finished.1
        } else {
            Metrics.log("meeting_finish_timeout")
            // Lo que ya llegó, más lo provisional de este momento.
            if !liveMe.trimmed.isEmpty {
                meFinals.append(Segment(speaker: "Yo", start: (meFinals.last?.start ?? 0) + 1, text: liveMe.trimmed))
            }
            if !liveOthers.trimmed.isEmpty {
                othersFinals.append(Segment(speaker: "Otros", start: (othersFinals.last?.start ?? 0) + 1, text: liveOthers.trimmed))
            }
        }
        me = nil; others = nil
        liveMe = ""; liveOthers = ""
        merge(force: true)

        let meetingURL = fileURL
        var saved = savedEarly
        if segments.isEmpty {
            // Sin texto, el archivo solo tiene el título y la fecha que puso el autoguardado: no queda una
            // reunión vacía en la lista (ni cuenta en Estadísticas).
            if let meetingURL { try? FileManager.default.removeItem(at: meetingURL) }
        } else {
            saved = writeFile()
        }
        let text = transcriptForAI()
        isFinishing = false
        MeetingStore.shared.reload()

        // Que nunca termine en silencio: si no hubo texto o no se pudo guardar, se dice por qué.
        noteSummaryID = nil
        if segments.isEmpty {
            note = speechError.map { "No pude transcribir: \($0.localizedDescription)" }
                ?? (blocked ? Self.blockedNote : "No escuché nada en la reunión.")
        } else if !saved {
            note = "No pude guardar la reunión en el disco."
            HUD.shared.flash("No pude guardar la reunión", ifIdle: true)
        } else if othersFinals.isEmpty, blocked {
            note = Self.blockedNote
        } else {
            note = nil
        }
        let fields: [String: Any] = [
            "minutes": (endedAt ?? Date()).timeIntervalSince(startedAt ?? Date()) / 60,
            "segments_me": meFinals.count, "segments_others": othersFinals.count,
            "words": segments.reduce(0) { $0 + TextUtil.words($1.text).count },
            "summarized": false, "model": llm.activeModelName,
        ]
        guard summarize, saved, !segments.isEmpty, let url = meetingURL else {
            Metrics.log("meeting", fields)
            return
        }
        let id = url.deletingPathExtension().lastPathComponent
        // Al detalle de una vez (antes saltaba solo minutos después, al terminar el resumen).
        Navigation.shared.openMeetingID = id
        Navigation.shared.pane = .meetings
        guard Prefs.engine != .off else {
            Metrics.log("meeting", fields)
            return
        }
        summarizingIDs.insert(id)   // ya, para que el detalle muestre «Haciendo el resumen…» desde el primer instante
        Task { await self.summarizeFile(id: id, url: url, text: text, log: fields) }
    }

    /// Vuelve a hacer el resumen de una reunión guardada (por ejemplo, tras cambiar de modelo) con el archivo
    /// tal como está ahora en el disco: si corregiste la transcripción a mano, resume tu versión.
    func resummarize(_ doc: MeetingDoc) async {
        guard !summarizingIDs.contains(doc.id) else { return }
        guard let fresh = MeetingDoc.load(doc.url) else { MeetingStore.shared.reload(); return }
        guard !fresh.transcript.isEmpty else { return }
        let text = fresh.transcript.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
        await summarizeFile(id: doc.id, url: doc.url, text: text)
    }

    /// Título y resumen de una reunión ya guardada. Usa solo estos valores, no el estado de la grabación:
    /// mientras resume ya se puede estar grabando otra reunión. `log`: al terminar una reunión, su registro.
    private func summarizeFile(id: String, url: URL, text: String, log fields: [String: Any]? = nil) async {
        summarizingIDs.insert(id)
        summaryProblem[id] = nil
        defer { summarizingIDs.remove(id) }
        await waitForLoadingAI()
        let t0 = Date()
        // El Diccionario aquí: el resumen al terminar y «Rehacer resumen» quedan iguales.
        let summary = await llm.summarize(text).map(TextUtil.applyDictionary)
        let seconds = Date().timeIntervalSince(t0)
        var problem: String?
        if let summary {
            // Si ya no está (la mandaste a la Papelera mientras resumía), no se vuelve a crear.
            if let current = try? String(contentsOf: url, encoding: .utf8) {
                var title: String?
                if Self.hasAutomaticTitle(current) { title = await llm.meetingTitle(from: summary) }
                if !Self.writeSummary(summary, title: title, to: url) { problem = "no pude guardar el resumen en el archivo." }
            }
        } else {
            problem = "no pude hacer el resumen. \(failureReason())"
        }
        if let problem {
            summaryProblem[id] = problem.capitalizedFirst
            // Al terminar una reunión también va en la lista, si no se está grabando otra.
            if fields != nil, !isRecording, !isFinishing {
                note = "La transcripción quedó guardada, pero \(problem)"
                noteSummaryID = id
            }
        } else if noteSummaryID == id {
            note = nil
            noteSummaryID = nil
        }
        if var fields {
            fields["summarized"] = summary != nil
            fields["summary_s"] = seconds
            Metrics.log("meeting", fields)
        }
        MeetingStore.shared.reload()
    }

    /// La IA integrada a medio cargar (recién abierta la app o tras presionar fn): `summarize` no espera
    /// una carga en curso y el resumen fallaba sin razón. Se espera hasta 2 min.
    private func waitForLoadingAI() async {
        let limit = Date().addingTimeInterval(120)
        while Prefs.engine == .local, llm.status == .loading, Date() < limit {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Por qué no salió un resumen, dicho de forma que sirva (antes era siempre «Prueba Rehacer», que
    /// fallaba igual).
    private func failureReason() -> String {
        var reason: String
        if Prefs.engine == .off {
            reason = "La IA está apagada. Enciéndela en Ajustes."
        } else if llm.status != .ready {
            reason = llm.statusText
        } else if let e = llm.lastSummaryError {
            reason = e
        } else {
            reason = "La IA no respondió. Vuelve a intentarlo en un rato."
        }
        if let last = reason.last, !".…!?".contains(last) { reason += "." }
        return reason
    }

    /// Las frases finales de los dos, en orden. Lo provisional va aparte (liveMe/liveOthers): la lista se
    /// rearma solo cuando llega una frase final, no con cada palabra (se redibujaba toda la transcripción).
    private func merge(force: Bool = false) {
        let count = meFinals.count + othersFinals.count
        guard force || count != mergedCount else { return }
        mergedCount = count
        segments = (meFinals + othersFinals).sorted { $0.start < $1.start }
    }

    /// Une frases seguidas de la misma persona en párrafos de hasta ~1.500 caracteres (una clase entera
    /// de una sola voz ya no queda en una línea gigante) y aplica tu Diccionario.
    private var paragraphs: [Segment] {
        var out: [Segment] = []
        for s in segments {
            if var last = out.last, last.speaker == s.speaker, last.text.count < 1500 {
                last.text += " " + s.text
                out[out.count - 1] = last
            } else {
                out.append(s)
            }
        }
        // Una vez por párrafo (no por frase): esto corre cada 15 s en el hilo principal. Las reglas del
        // Diccionario ya vienen compiladas (TextUtil las guarda), así que no se recompilan en cada llamada.
        return out.map { var p = $0; p.text = TextUtil.applyDictionary(p.text); return p }
    }

    private func transcriptForAI() -> String {
        paragraphs.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
    }

    /// Guarda la transcripción. El resumen lo pone después `writeSummary`, sin rearmar el archivo.
    /// Devuelve si quedó en el disco (antes fallaba en silencio y la píldora decía «Reunión guardada»).
    @discardableResult
    private func writeFile() -> Bool {
        guard let fileURL, let startedAt else { return false }
        let es = Locale(identifier: "es")
        let full = DateFormatter(); full.locale = es; full.dateFormat = "d 'de' MMMM 'de' yyyy, HH:mm"
        let short = DateFormatter(); short.locale = es; short.dateFormat = "d 'de' MMMM"
        let minutes = max(1, Int(((endedAt ?? Date()).timeIntervalSince(startedAt) / 60).rounded()))
        var md = "# Reunión del \(short.string(from: startedAt))\n\n"
        md += "Fecha: \(full.string(from: startedAt)) · Duración: \(minutes) min · Transcrito en tu Mac con Susurro\n\n"
        md += "## Transcripción\n\n"
        for p in paragraphs {
            md += "**[\(Self.timestamp(p.start))] \(p.speaker):** \(p.text)\n\n"
        }
        // Si borraron la carpeta durante la reunión, se vuelve a crear.
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try md.write(to: fileURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    static func timestamp(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    // MARK: - Resumen en el archivo

    private static let automaticTitle = #"^# Reunión del \d{1,2} de \p{L}+\s*$"#

    /// La primera línea «# …» (el título), como la lee MeetingDoc.
    private static func titleRange(in md: String) -> Range<String.Index>? {
        md.range(of: #"(?m)^# .*$"#, options: .regularExpression)
    }

    /// ¿Falta el título o sigue siendo el automático («Reunión del 13 de diciembre»)? Solo entonces se
    /// pone el de la IA: un título que escribiste a mano se queda.
    static func hasAutomaticTitle(_ md: String) -> Bool {
        guard let r = titleRange(in: md) else { return true }
        return md[r].range(of: automaticTitle, options: .regularExpression) != nil
    }

    /// Pone el resumen en el .md tal como está ahora en el disco: reemplaza solo la sección «## Resumen» (o
    /// la agrega antes de «## Transcripción»). Lo que editaste a mano (notas, título, transcripción, la
    /// línea de fecha) se queda; antes se rearmaba el archivo entero y se perdía. Si el archivo ya no está,
    /// no lo crea.
    static func writeSummary(_ summary: String, title: String?, to url: URL) -> Bool {
        guard var md = try? String(contentsOf: url, encoding: .utf8) else { return false }
        // Los títulos del resumen van con «###»: así un «## …» siempre es una sección del archivo.
        let body = summary.trimmed.replacingOccurrences(of: #"(?m)^#{1,2} "#, with: "### ", options: .regularExpression)
        let block = "## Resumen\n\n\(body)\n\n"
        if let start = md.range(of: #"(?m)^## Resumen[ \t]*$"#, options: .regularExpression) {
            // Hasta la siguiente sección (la transcripción o una que agregaste). Los títulos propios del
            // resumen, que en archivos viejos podían venir con «##», son parte del resumen.
            let next = md.range(of: #"(?mi)^#{1,2} +(?! *(?:en pocas palabras|lo que se habló|puntos clave|decisiones|tareas)\b)"#,
                                options: .regularExpression, range: start.upperBound..<md.endIndex)
            md.replaceSubrange(start.lowerBound..<(next?.lowerBound ?? md.endIndex), with: block)
        } else if let t = md.range(of: #"(?m)^## Transcripción[ \t]*$"#, options: .regularExpression) {
            md.insert(contentsOf: block, at: t.lowerBound)
        } else {
            while md.last?.isWhitespace == true { md.removeLast() }
            md += (md.isEmpty ? "" : "\n\n") + block
        }
        if let title = title?.trimmed, !title.isEmpty {
            if let r = titleRange(in: md) {
                if md[r].range(of: automaticTitle, options: .regularExpression) != nil { md.replaceSubrange(r, with: "# \(title)") }
            } else {
                md = "# \(title)\n\n" + md
            }
        }
        do {
            try md.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Plazos

    nonisolated private static func finishing(_ session: SpeechSession?) async -> [Segment] {
        await session?.finish() ?? []
    }
}

/// Lista de reuniones guardadas, para la interfaz.
@MainActor
final class MeetingStore: ObservableObject {
    static let shared = MeetingStore()
    @Published private(set) var meetings: [MeetingDoc] = []
    /// Lo ya leído, por archivo y fecha de modificación: recargar solo vuelve a leer lo que cambió (antes
    /// se leían y analizaban todas las reuniones en el hilo principal en cada recarga).
    private var cache: [URL: (date: Date, doc: MeetingDoc)] = [:]

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.meetings,
                                                                  includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var seen: [URL: (date: Date, doc: MeetingDoc)] = [:]
        for url in files where url.pathExtension == "md" {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if let cached = cache[url], cached.date == date {
                seen[url] = cached
            } else if let doc = MeetingDoc.load(url) {
                seen[url] = (date, doc)
            }
        }
        cache = seen   // los borrados salen solos
        // La reunión en curso no va en «Guardadas» hasta quedar completa.
        let active = AppModel.shared.meeting.activeID
        let list = seen.values.map { $0.doc }
            .filter { $0.id != active }
            .sorted { $0.date != $1.date ? $0.date > $1.date : $0.id > $1.id }
        if list != meetings { meetings = list }
    }

    func delete(_ doc: MeetingDoc) {
        try? FileManager.default.trashItem(at: doc.url, resultingItemURL: nil)
        reload()
    }
}
