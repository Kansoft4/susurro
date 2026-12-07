import AppKit

struct HistoryItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var date: Date
    var raw: String
    var text: String
    var usedAI: Bool
    var seconds: Double
    var audioSeconds: Double? = nil

    var wordCount: Int { text.split(whereSeparator: \.isWhitespace).count }
}

/// Mantén fn → escucha. Suelta → corrige y pega.
/// Doble toque de fn (o fn + espacio) → manos libres hasta que vuelvas a presionar fn. Esc cancela.
@MainActor
final class DictationController: ObservableObject {
    enum State: Equatable { case idle, listening(handsFree: Bool), processing }

    @Published private(set) var state: State = .idle
    var onResult: ((HistoryItem) -> Void)?

    private let llm: LLMService
    private let hud = HUD.shared
    private var mic: MicCapture?
    private var session: SpeechSession?
    private var pressedAt = Date.distantPast
    private var lastTapAt = Date.distantPast
    private var ignoreNextRelease = false
    private var revealWork: DispatchWorkItem?

    init(llm: LLMService) {
        self.llm = llm
        hud.onCancel = { [weak self] in self?.cancel(reason: "píldora") }
        hud.onStop = { [weak self] in self?.finish() }
    }

    var statusText: String {
        switch state {
        case .idle: return "Listo · mantén fn para dictar"
        case .listening(let handsFree): return handsFree ? "Escuchando (manos libres)…" : "Escuchando…"
        case .processing: return "Puliendo el texto…"
        }
    }

    /// Clic en el micrófono de la píldora: empieza en manos libres, o termina si ya estaba escuchando.
    func toggleFromPill() {
        switch state {
        case .idle:
            pressedAt = Date()
            begin(handsFree: true)
        case .listening:
            finish()
        case .processing:
            break
        }
    }

    func handle(_ event: FnKeyMonitor.Event) -> Bool {
        let now = Date()
        switch event {
        case .fnDown:
            switch state {
            case .idle:
                let doubleTap = now.timeIntervalSince(lastTapAt) < 0.45
                pressedAt = now
                if doubleTap {
                    lastTapAt = .distantPast
                    ignoreNextRelease = true
                }
                begin(handsFree: doubleTap)
            case .listening(handsFree: true):
                ignoreNextRelease = true
                finish()
            default:
                break
            }
            return false
        case .fnUp:
            if ignoreNextRelease { ignoreNextRelease = false; return false }
            guard state == .listening(handsFree: false) else { return false }
            if now.timeIntervalSince(pressedAt) < 0.3 {
                cancel(reason: nil)   // fue un toque: quizá el primero de un doble toque (no cuenta)
                lastTapAt = now
            } else {
                finish()
            }
            return false
        case .space:
            guard state == .listening(handsFree: false) else { return false }
            state = .listening(handsFree: true)
            ignoreNextRelease = true
            revealNow()
            return true
        case .escape:
            guard case .listening = state else { return false }
            cancel(reason: "esc")
            return true
        case .otherKey:
            // fn + otra tecla es un atajo del sistema (fn+F, fn+flechas…), no un dictado.
            if state == .listening(handsFree: false) { cancel(reason: nil) }
            return false
        case .meetingShortcut:
            return false
        }
    }

    private func begin(handsFree: Bool) {
        guard AppModel.shared.micOK else {
            hud.flash("Falta el permiso de micrófono")
            return
        }
        // Respuesta inmediata: la píldora y el sonido aparecen apenas presionas fn.
        state = .listening(handsFree: handsFree)
        revealNow()
        let session = SpeechSession(locale: Locale(identifier: Prefs.locale), speaker: "Yo")
        let mic = MicCapture()
        mic.onBuffer = { [weak session] buffer in session?.feed(buffer) }
        let hud = self.hud
        mic.onLevel = { level in Task { @MainActor in hud.push(level: level) } }
        mic.onError = { [weak self] error in
            guard let self, self.mic === mic else { return }
            self.cancel(reason: "micrófono")
            self.hud.flash("No pude abrir el micrófono")
        }
        mic.start()
        PasteTarget.prepare()
        session.begin(vocabulary: Prefs.vocabulary)
        self.mic = mic
        self.session = session
        llm.prewarm()
    }

    private func revealNow() {
        revealWork?.cancel()
        guard case .listening(let handsFree) = state else { return }
        hud.show(handsFree ? .handsFree : .listening)
        Sounds.start()
    }

    private func finish() {
        guard case .listening(let handsFree) = state, let session else { return }
        let released = Date()
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        revealWork?.cancel()
        state = .processing
        mic?.stop()
        mic = nil
        self.session = nil
        hud.show(.processing)
        Sounds.stop()
        let spoken = Date().timeIntervalSince(pressedAt)

        Task { @MainActor in
            let segments = await session.finish()
            let raw = segments.map(\.text).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let asr = Date().timeIntervalSince(released)
            guard !raw.isEmpty else {
                if let error = session.error {
                    hud.flash("Error de voz: \(error.localizedDescription)")
                } else {
                    hud.flash("No escuché nada")
                }
                Metrics.log("dictation_empty", ["held_s": spoken, "error": session.error?.localizedDescription ?? "", "app": app ?? ""])
                state = .idle
                return
            }
            let t0 = Date()
            let (text, usedAI) = await llm.clean(raw)
            let seconds = Date().timeIntervalSince(t0)
            // Sin campo de texto no se pega a ciegas: aparece una tarjeta con el texto y «Copiar».
            let target = PasteTarget.current()
            if target != .none { Paster.paste(text) }
            let item = HistoryItem(date: Date(), raw: raw, text: text, usedAI: usedAI, seconds: seconds, audioSeconds: spoken)
            if target != .none { AutoDictionary.shared.watchAfterPaste(text, dictation: item.id.uuidString) }
            hud.hide()
            if target != .text { ResultCard.shared.show(text, pasted: target == .unknown) }
            state = .idle
            onResult?(item)
            StatsStore.shared.record(StatsStore.stat(raw: raw, text: text, date: item.date, audio: spoken, usedAI: usedAI,
                                                     app: app, latency: Date().timeIntervalSince(released)))
            let o = llm.lastOutcome
            var fields: [String: Any] = [
                "id": item.id.uuidString, "app": app ?? "?", "hands_free": handsFree,
                "audio_s": spoken, "asr_s": asr, "ai_s": o.seconds, "total_s": Date().timeIntervalSince(released),
                "words_raw": TextUtil.words(raw).count, "words": TextUtil.words(text).count,
                "ai_needed": o.needed, "ai_used": o.used, "ai_rejected": o.rejected != nil,
                "engine": Prefs.engine.rawValue, "model": llm.activeModelName, "correction": Prefs.correction.rawValue,
                "legacy_speech": SpeechSession.usesLegacy, "paste_target": target.rawValue, "raw": raw, "text": text,
            ]
            if let rejected = o.rejected { fields["ai_rejected_text"] = rejected }
            if let error = o.error { fields["ai_error"] = error }
            Metrics.log("dictation", fields)
        }
    }

    private func cancel(reason: String?) {
        if let reason, case .listening = state {
            Metrics.log("dictation_cancelled", ["reason": reason, "held_s": Date().timeIntervalSince(pressedAt)])
        }
        revealWork?.cancel()
        mic?.stop()
        mic = nil
        if let session { Task { await session.cancel() } }
        session = nil
        state = .idle
        hud.hide()
    }
}
