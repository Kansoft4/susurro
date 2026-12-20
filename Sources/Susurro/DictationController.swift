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

/// Cuánto tarda en arrancar un dictado, contado desde que presionaste fn (reloj del sistema).
/// Va al registro de uso de cada dictado: así se ve si la demora está en la tecla, la píldora o el micrófono.
final class StartTimes: @unchecked Sendable {
    private let pressed: Double
    private let keyLag: Double
    private let lock = NSLock()
    private var marks: [String: Double] = [:]

    init(keyLag: Double?) {
        self.keyLag = max(0, keyLag ?? 0)
        pressed = Self.now - self.keyLag
    }

    static var now: Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

    /// Anota la primera vez que pasa algo ("pill", "mic", "speech"). Se puede llamar desde cualquier hilo.
    func mark(_ name: String) {
        let t = Self.now - pressed
        lock.lock(); defer { lock.unlock() }
        if marks[name] == nil { marks[name] = t }
    }

    var fields: [String: Any] {
        lock.lock(); defer { lock.unlock() }
        var f: [String: Any] = ["key_lag_s": keyLag]
        for (name, t) in marks { f[name + "_s"] = t }
        if let swap = Metrics.swapUsedGB() { f["swap_gb"] = swap }
        return f
    }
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
    private var startTimes: StartTimes?
    /// Sube con cada dictado. Si empiezas otro mientras el anterior se pule, el anterior ya no toca
    /// la píldora ni el estado (antes fn se ignoraba en ese rato y lo que decías se perdía).
    private var generation = 0
    /// La entrega (pegar, tarjeta, historial) del último dictado. Cada dictado espera a la del anterior:
    /// así se pegan en el orden en que hablaste aunque el segundo, más corto, se pula antes.
    private var lastDelivery: Task<Void, Never>?
    /// La tarjeta de un dictado que terminó mientras dictabas otro: sale al terminar ese, para no tapar
    /// la onda del que estás diciendo.
    private var pendingCard: (text: String, pasted: Bool, moved: Bool)?
    /// Dictados que aún se pulen. Si cancelas otro (o sale vacío) mientras tanto, la píldora vuelve a
    /// «Puliendo» en vez de quedar en reposo y que el anterior se pegue después sin aviso.
    private var polishing = 0
    /// Cuándo se pegó el último dictado: dos en cola se separan para que la app alcance a leer el primero.
    private var lastPasteAt = Date.distantPast
    /// Bloqueaste la pantalla, se durmió el Mac o cambiaste de sesión: lo que termine de pulirse en ese
    /// rato queda en Inicio, sin pegar a ciegas.
    private var awayNoticed = false

    init(llm: LLMService) {
        self.llm = llm
        hud.onCancel = { [weak self] in self?.cancel(reason: "píldora") }
        hud.onStop = { [weak self] in self?.finish() }
        // Con la pantalla bloqueada, el Mac dormido o en otra sesión no se sigue escuchando (manos libres
        // dejaba el micrófono abierto). Lo dicho queda en Inicio; no se pega a ciegas al volver.
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopWhileAway() }
        }
        distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.awayNoticed = false }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopWhileAway() }
        }
        workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.awayNoticed = false }
        }
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopWhileAway() }
        }
        // Al despertar con la pantalla bloqueada se sigue lejos: eso lo dice la sesión (isAway).
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.awayNoticed = false }
        }
    }

    private func stopWhileAway() {
        awayNoticed = true
        guard case .listening = state else { return }
        finish(deliver: false)
    }

    /// ¿Estás lejos del Mac? Lo que anotaron los avisos o, por si uno no llegó, lo que dice la sesión ahora.
    private var isAway: Bool {
        if awayNoticed { return true }
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        let locked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
        let onConsole = session["kCGSSessionOnConsoleKey"] as? Bool ?? true
        return locked || !onConsole
    }

    /// Un aviso en la píldora. Si otro dictado se sigue puliendo, al terminar el aviso vuelve «Puliendo»
    /// (antes quedaba en reposo y el otro se pegaba después sin aviso).
    private func notify(_ text: String) {
        hud.flash(text, then: polishing > 0 ? .processing : nil)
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
            pressedAt = Date()
            begin(handsFree: true)
        }
    }

    /// La guía de inicio prueba la tecla fn: mientras esto existe, fn solo ilumina la tecla de la guía y no dicta.
    var keyProbe: ((FnKeyMonitor.Event) -> Bool)?

    func handle(_ event: FnKeyMonitor.Event) -> Bool {
        if let keyProbe, state == .idle, keyProbe(event) { return true }
        let now = Date()
        switch event {
        case .fnDown:
            switch state {
            case .idle, .processing:
                // Si el anterior se sigue puliendo, se pega cuando esté. El doble toque vale también en
                // ese rato (un toque suelto deja la píldora en «Puliendo», no en reposo).
                let doubleTap = now.timeIntervalSince(lastTapAt) < 0.45
                pressedAt = now
                if doubleTap {
                    lastTapAt = .distantPast
                    ignoreNextRelease = true
                }
                begin(handsFree: doubleTap, keyLag: FnKeyMonitor.lastFnLag)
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
            // Si otro se sigue puliendo, la píldora vuelve a «Puliendo» (lo dejó así cancel).
            if polishing == 0 { hud.flash("Dictado cancelado") }
            return true
        case .otherKey:
            // fn + otra tecla al empezar es un atajo del sistema (fn+F, fn+flechas…), no un dictado.
            // Ya dictando, rozar Control u otra tecla no borra lo que llevas.
            if state == .listening(handsFree: false), now.timeIntervalSince(pressedAt) < 0.6 { cancel(reason: nil) }
            return false
        case .meetingShortcut:
            return false
        }
    }

    private func begin(handsFree: Bool, keyLag: Double? = nil) {
        let app = AppModel.shared
        guard app.micOK else {
            notify("Falta el permiso de micrófono")
            return
        }
        // Sin voz lista (con un problema, descargándose o preparándose tras cambiar el idioma), el micrófono
        // grababa para nada y lo dicho se perdía al soltar. Como en las reuniones. Si falló una descarga, se reintenta.
        if app.speechFix != nil || !app.speechReady {
            notify(app.speechFix != nil ? "La voz aún no está lista · mira Inicio" : "La voz se está preparando · espera un momento")
            app.retrySpeechIfStale()
            return
        }
        // La tarjeta tapaba la píldora del dictado nuevo; el texto sigue en Inicio.
        ResultCard.shared.dismissIfNotHovered()
        generation += 1
        let times = StartTimes(keyLag: keyLag)
        startTimes = times
        // Respuesta inmediata: la píldora y el sonido aparecen apenas presionas fn.
        state = .listening(handsFree: handsFree)
        revealNow()
        // Cuando el hilo principal queda libre, la píldora ya se puede dibujar.
        DispatchQueue.main.async { times.mark("pill") }
        let session = SpeechSession(locale: Locale(identifier: Prefs.locale), speaker: "Yo")
        session.onReady = { times.mark("speech") }
        let mic = MicCapture()
        mic.onBuffer = { [weak session] buffer in
            times.mark("mic")
            session?.feed(buffer)
        }
        let hud = self.hud
        mic.onLevel = { level in Task { @MainActor in hud.push(level: level) } }
        mic.onError = { [weak self] error in
            guard let self, self.mic === mic else { return }
            self.cancel(reason: "micrófono")
            self.notify(Microphone.isNoMicrophone(error) ? "No hay ningún micrófono conectado" : "No pude abrir el micrófono")
        }
        mic.start()
        PasteTarget.prepare()
        session.begin(vocabulary: Prefs.vocabulary, install: false)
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

    /// `deliver: false` (pantalla bloqueada, Mac dormido): el texto solo queda en Inicio, sin pegar ni tarjeta.
    private func finish(deliver: Bool = true) {
        guard case .listening(let handsFree) = state, let session else { return }
        let released = Date()
        let front = NSWorkspace.shared.frontmostApplication
        let app = front?.localizedName
        let targetPID = front?.processIdentifier
        let gen = generation
        revealWork?.cancel()
        state = .processing
        mic?.stop()
        mic = nil
        self.session = nil
        hud.show(.processing)
        showPendingCard()
        Sounds.stop()
        let spoken = Date().timeIntervalSince(pressedAt)
        let times = startTimes
        startTimes = nil

        let previous = lastDelivery
        polishing += 1
        lastDelivery = Task { @MainActor in
            // Con plazo: si el reconocedor se cuelga al terminar, este dictado sale vacío en vez de quedarse
            // «Puliendo» para siempre y retener a todos los que vengan después (cada uno espera al anterior).
            let finished = await Deadline.within(seconds: 10) { await session.finish() }
            let raw = (finished ?? []).map(\.text).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let asr = Date().timeIntervalSince(released)
            guard !raw.isEmpty else {
                polishing -= 1
                if generation == gen {
                    // Los errores de Apple van al registro (no cabían en la píldora); los nuestros dicen qué hacer.
                    let failed = finished == nil || session.error != nil
                    notify(session.hint ?? (failed ? "No pude transcribir · intenta otra vez" : "No escuché nada"))
                    if polishing == 0 { state = .idle }
                } else {
                    settle()
                }
                llm.dictationEnded()
                let error = finished == nil ? "finish_timeout" : session.error?.localizedDescription ?? ""
                Metrics.log("dictation_empty", ["held_s": spoken, "error": error,
                                                "speech_diag": session.diagnostic ?? "", "app": app ?? ""]
                    .merging(times?.fields ?? [:]) { a, _ in a })
                // El aviso sale ya, pero la cadena sigue: el siguiente dictado también espera a los anteriores.
                await Self.waitFor(previous)
                return
            }
            // Si el anterior aún se pule, este espera a que se pegue (y el plazo de la IA cuenta desde
            // entonces, no mientras el otro la ocupa).
            await Self.waitFor(previous)
            let t0 = Date()
            let (text, usedAI, o) = await llm.clean(raw)
            let seconds = Date().timeIntervalSince(t0)
            // Solo muletillas («eh», «mmm»): no se pega ni se guarda nada.
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                polishing -= 1
                if generation == gen {
                    notify("No escuché nada")
                    if polishing == 0 { state = .idle }
                } else {
                    settle()
                }
                llm.dictationEnded()
                Metrics.log("dictation_empty", ["held_s": spoken, "app": app ?? "", "raw": raw]
                    .merging(times?.fields ?? [:]) { a, _ in a })
                return
            }
            // Si mientras se pulía bloqueaste la pantalla o se durmió el Mac, no se pega a ciegas: queda en Inicio.
            var present = deliver && !isAway
            if present {
                // Dos dictados en cola: el segundo espera a que la app alcance a leer el primero del portapapeles
                // (⌘V solo manda la tecla; una app lenta lo leía tarde y pegaba dos veces el segundo).
                let wait = Paster.readWindow - Date().timeIntervalSince(lastPasteAt)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            }
            // Sin campo de texto no se pega a ciegas: aparece una tarjeta con el texto y «Copiar».
            // Si mientras se pulía cambiaste de app, no se pega a ciegas en la nueva (podía ir al chat equivocado).
            let frontChanged = { targetPID != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier != targetPID }
            var moved = frontChanged()
            var target: PasteTarget = .none
            if present, !moved {
                target = await AutoDictionary.offMain { PasteTarget.current() }
                // Preguntarle a la app puede tardar ~1 s (apps lentas con Accesibilidad): se revisa otra vez
                // justo antes de pegar, si no el ⌘V caía en la app a la que te cambiaste en ese rato.
                if isAway {
                    present = false
                    target = .none
                } else if frontChanged() {
                    moved = true
                    target = .none
                }
            }
            if target != .none {
                Paster.paste(text)
                lastPasteAt = Date()
            }
            let item = HistoryItem(date: Date(), raw: raw, text: text, usedAI: usedAI, seconds: seconds, audioSeconds: spoken)
            if target != .none { AutoDictionary.shared.watchAfterPaste(text, dictation: item.id.uuidString) }
            polishing -= 1
            settle()
            if present, target != .text { showCard(text, pasted: target == .unknown, moved: moved) }
            onResult?(item)
            StatsStore.shared.record(StatsStore.stat(raw: raw, text: text, date: item.date, audio: spoken, usedAI: usedAI,
                                                     app: app, latency: Date().timeIntervalSince(released)))
            var fields: [String: Any] = [
                "id": item.id.uuidString, "app": app ?? "?", "hands_free": handsFree,
                "audio_s": spoken, "asr_s": asr, "ai_s": o.seconds, "total_s": Date().timeIntervalSince(released),
                "words_raw": TextUtil.words(raw).count, "words": TextUtil.words(text).count,
                "ai_needed": o.needed, "ai_used": o.used, "ai_rejected": o.rejected != nil,
                "engine": Prefs.engine.rawValue, "model": llm.activeModelName, "correction": Prefs.correction.rawValue,
                "legacy_speech": SpeechSession.usesLegacy, "paste_target": target.rawValue, "raw": raw, "text": text,
                "away": deliver && !present,
            ]
            if let rejected = o.rejected { fields["ai_rejected_text"] = rejected }
            if let error = o.error { fields["ai_error"] = error }
            fields.merge(times?.fields ?? [:]) { a, _ in a }
            Metrics.log("dictation", fields)
        }
    }

    /// Espera la entrega del dictado anterior, con plazo: uno trabado no retiene para siempre a los siguientes.
    /// 30 s alcanzan para un dictado largo con una IA lenta (la voz y la IA ya tienen cada una su plazo).
    private static func waitFor(_ previous: Task<Void, Never>?) async {
        guard let previous else { return }
        _ = await Deadline.within(seconds: 30) { await previous.value }
    }

    private func cancel(reason: String?) {
        if let reason, case .listening = state {
            Metrics.log("dictation_cancelled", ["reason": reason, "held_s": Date().timeIntervalSince(pressedAt)]
                .merging(startTimes?.fields ?? [:]) { a, _ in a })
        }
        startTimes = nil
        revealWork?.cancel()
        mic?.stop()
        mic = nil
        if let session { Task { await session.cancel() } }
        session = nil
        state = .idle
        settle()
        showPendingCard()
        llm.dictationEnded()
    }

    /// Tras un dictado que termina, sale vacío o se cancela: si otro se sigue puliendo, la píldora vuelve a
    /// «Puliendo»; si no, a reposo. Mientras escuchas otro no se toca.
    private func settle() {
        if case .listening = state { return }
        if polishing > 0 {
            state = .processing
            hud.show(.processing)
        } else {
            state = .idle
            hud.hide()
        }
    }

    private func showCard(_ text: String, pasted: Bool, moved: Bool) {
        if case .listening = state { pendingCard = (text, pasted, moved); return }
        ResultCard.shared.show(text, pasted: pasted, moved: moved)
    }

    private func showPendingCard() {
        guard let card = pendingCard else { return }
        pendingCard = nil
        ResultCard.shared.show(card.text, pasted: card.pasted, moved: card.moved)
    }
}
