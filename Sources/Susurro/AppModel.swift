import AppKit
import AVFoundation
import Speech

/// Estado global. Todo arranca cuando abres la app y todo se apaga con Cmd+Q.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let llm = LLMService()
    lazy var dictation = DictationController(llm: llm)
    lazy var meeting = MeetingController(llm: llm)
    let ai = AIConnector()
    private let keys = FnKeyMonitor()

    @Published var micOK = false
    /// macOS ya respondió que no (o lo restringe): el aviso no vuelve a salir, solo Ajustes del Sistema.
    @Published var micDenied = false
    /// Bloqueado por quien administra el Mac (perfil o Tiempo en pantalla): desde Ajustes del Sistema no se puede activar.
    @Published var micRestricted = false
    /// Las barras de la guía de inicio: reciben el nivel del micrófono mientras estás en ese paso.
    weak var guideMeter: MicMeter?
    @Published var axOK = false
    @Published var keysActive = false
    @Published var speechStatus = "Preparando el reconocimiento de voz…"
    @Published var speechReady = false
    /// macOS 14 y 15: qué falta para que la voz funcione (permiso o idioma sin internet).
    @Published var speechFix: SpeechFix?
    enum SpeechFix { case permission, dictation, retry }
    private var lastSpeechTry = Date.distantPast
    /// Hay un intento de preparar la voz en curso (una descarga puede durar más que los 30 s del reintento):
    /// el sondeo no lanza otro encima, que bajaría lo mismo dos veces.
    private(set) var preparingSpeech = false
    /// Cada intento lleva su número: si mientras tanto empezó otro (cambiaste el idioma), el viejo no toca nada.
    private var speechGeneration = 0
    @Published var history: [HistoryItem] = []
    @Published var wisprRunning = false
    @Published var fnKeyAction = 0   // 0 = "No hacer nada" en Ajustes > Teclado

    private var pollTimer: Timer?
    private var metricsTimer: Timer?
    private var warmAnalyzer: AnyObject?   // SpeechAnalyzer listo (macOS 26)
    private var started = false

    static var capturing: Bool { Paths.isDemo && CommandLine.arguments.contains("--screenshots") }

    func startup() {
        guard !started else { return }
        started = true
        Prefs.register()
        loadHistory()
        StatsStore.shared.load(history: history)
        dictation.onResult = { [weak self] item in self?.addHistory(item) }
        refreshSystemState()   // con el permiso ya dado, deja el micrófono listo para arrancar al instante
        // La primera vez, los permisos los pide cada paso de la guía (no dos avisos de golpe al abrir).
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined, Prefs.onboarded {
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                Task { @MainActor in
                    AppModel.shared.micOK = ok
                    if ok { Microphone.shared.warmUp() }
                }
            }
        }
        Sounds.warmUp()
        if !axOK && !Self.capturing && Prefs.onboarded { requestAccessibility() }
        startKeysIfPossible()
        // Al volver de Ajustes del Sistema el permiso se marca al instante, sin esperar el sondeo.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                AppModel.shared.refreshSystemState()
                AppModel.shared.startKeysIfPossible()
            }
        }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            Task { @MainActor in
                AppModel.shared.refreshSystemState()
                AppModel.shared.startKeysIfPossible()
                let app = AppModel.shared
                // Permiso o idioma: se revisa seguido. Un error (sin internet, descarga fallida): cada 30 s.
                // Nunca encima de un intento en curso (en 14/15 volvía a pedir el permiso con el aviso abierto).
                if !app.preparingSpeech, let fix = app.speechFix,
                   fix != .retry || Date().timeIntervalSince(app.lastSpeechTry) > 30 {
                    await app.prepareSpeech()
                }
            }
        }
        Task { await prepareSpeech() }
        Task { await llm.startup() }
        Metrics.log("app_start", [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
            "macos": ProcessInfo.processInfo.operatingSystemVersionString, "ram_gb": ModelStore.macRAMGB,
            "engine": Prefs.engine.rawValue, "model": llm.activeModelName, "legacy_speech": SpeechSession.usesLegacy,
        ])
        Metrics.sampleResources(extra: [:])
        metricsTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in
            Task { @MainActor in
                let llm = AppModel.shared.llm
                Metrics.sampleResources(extra: ["engine": Prefs.engine.rawValue, "model": llm.activeModelName,
                                                "ai_status": "\(llm.status)",
                                                "meeting": AppModel.shared.meeting.isRecording])
            }
        }
        // «Conecta tu IA» se revisa al abrir esa pantalla: aquí lanzaba el comando de Claude Code (y este, otra
        // Susurro --mcp) en cada arranque sin que nadie lo pidiera.
        MeetingStore.shared.reload()
        HUD.shared.onDictate = { AppModel.shared.dictation.toggleFromPill() }
        HUD.shared.onMeeting = { AppModel.shared.toggleMeeting() }
        HUD.shared.hide()
    }

    func shutdown() async {
        Paster.restoreNow()   // tu portapapeles vuelve ya: la devolución de 1,5 s no alcanza a correr al salir
        pollTimer?.invalidate()
        metricsTimer?.invalidate()
        Metrics.log("app_quit", ["memory_gb": currentMemoryGB() ?? 0])
        keys.stop()
        if meeting.isRecording { await meeting.stop(summarize: false) }
        // ⌘Q con «Terminando la transcripción…»: lo provisional ya está en el disco, esto guarda la versión final.
        while meeting.isFinishing { try? await Task.sleep(for: .milliseconds(100)) }
        warmAnalyzer = nil
        await llm.shutdown()
    }

    // MARK: - Permisos y avisos

    /// Cada 2 s. Solo asigna lo que cambió: asignar igual redibujaba todas las pantallas abiertas.
    func refreshSystemState() {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        var mic = micStatus == .authorized
        var denied = micStatus == .denied || micStatus == .restricted
        var restricted = micStatus == .restricted
        var ax = AXIsProcessTrusted()
        if !ax && keys.isRunning { keys.stop() }   // se quitó el permiso: al volver a darlo, la tecla fn arranca de nuevo
        var active = keys.isRunning
        let wispr = NSWorkspace.shared.runningApplications.contains {
            ($0.bundleIdentifier ?? "").lowercased().contains("wispr") || ($0.localizedName ?? "").lowercased().contains("wispr")
        }
        // Sin el ajuste guardado, macOS usa el de fábrica (la 🌐 abre emojis o cambia de idioma): se avisa.
        let toolbox = UserDefaults(suiteName: "com.apple.HIToolbox")
        let fn = toolbox?.object(forKey: "AppleFnUsageType") == nil ? -1 : (toolbox?.integer(forKey: "AppleFnUsageType") ?? 0)
        if Self.capturing {   // capturas de demo: la app ya configurada
            mic = true
            denied = false
            restricted = false
            ax = true
            active = true
        }
        // Recién dado el permiso (en la guía o en Ajustes del Sistema): el primer dictado no arranca en frío.
        if mic && !micOK && !Self.capturing { Microphone.shared.warmUp() }
        if micOK != mic { micOK = mic }
        if micDenied != denied { micDenied = denied }
        if micRestricted != restricted { micRestricted = restricted }
        if axOK != ax { axOK = ax }
        if keysActive != active { keysActive = active }
        if wisprRunning != wispr { wisprRunning = wispr }
        if fnKeyAction != fn { fnKeyAction = fn }
    }

    /// ⌥M o el botón de la píldora: empieza o termina la reunión.
    func toggleMeeting() {
        if meeting.isRecording {
            Task { await meeting.stop() }
        } else if meeting.isFinishing {
            // Solo dura lo que tarda en cerrarse la transcripción (unos segundos); el resumen ya no bloquea.
            // Sin esto la tecla no hacía nada y parecía que estaba grabando.
            HUD.shared.flash("Espera: estoy guardando la reunión anterior", ifIdle: true)   // no tapa un dictado en curso
        } else {
            meeting.start()
        }
    }

    func requestMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                Task { @MainActor in
                    AppModel.shared.micOK = ok
                    AppModel.shared.micDenied = !ok
                    if ok { Microphone.shared.warmUp() }   // el primer dictado no arranca con el micrófono frío
                }
            }
        } else {
            openSettings("Privacy_Microphone")
        }
    }

    func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func quitWispr() {
        for app in NSWorkspace.shared.runningApplications
        where appName(app).contains("wispr") { app.terminate() }
    }

    private func appName(_ app: NSRunningApplication) -> String {
        ((app.bundleIdentifier ?? "") + " " + (app.localizedName ?? "")).lowercased()
    }

    func startKeysIfPossible() {
        guard axOK, !keys.isRunning, !CommandLine.arguments.contains("--screenshots") else { return }
        keys.handler = { event in
            MainActor.assumeIsolated {
                if event == .meetingShortcut {
                    AppModel.shared.toggleMeeting()
                    return true
                }
                return AppModel.shared.dictation.handle(event)
            }
        }
        let ok = keys.start()
        if keysActive != ok { keysActive = ok }   // si el tap falla, cada 2 s: asignar lo mismo redibuja todo
    }

    // MARK: - Voz

    func prepareSpeech() async {
        // Cada llamada es un intento nuevo y manda el último: uno viejo que termina tarde (otro idioma, un fallo
        // tardío) ya no pisa lo que dejó el nuevo. El sondeo y «Reintentar» no lanzan otro si hay uno en curso.
        speechGeneration += 1
        let gen = speechGeneration
        preparingSpeech = true
        defer { if gen == speechGeneration { preparingSpeech = false } }
        lastSpeechTry = Date()
        if speechFix == .retry { speechFix = nil }   // mientras reintenta no se muestra «Reintentar»
        let name = Prefs.locales.first { $0.id == Prefs.locale }?.name ?? Prefs.locale
        if SpeechSession.usesLegacy {
            await prepareLegacySpeech(name: name, gen: gen)
            return
        }
        guard #available(macOS 26, *) else { return }
        // Al cambiar de idioma la voz anterior ya no sirve: «Preparando la voz…» (y sin reuniones) hasta que
        // la nueva quede lista. Un idioma pedido mientras otro se preparaba no se pierde: cada llamada es un
        // intento nuevo y el anterior se descarta solo (speechGeneration).
        if speechReady { setSpeech("Preparando el reconocimiento de voz…", ready: false, fix: nil) }
        let locale = Locale(identifier: Prefs.locale)
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                guard gen == speechGeneration else { return }
                // Mientras baja se ve la ruedita (no «Reintentar») y no se dicta con un idioma que aún no está.
                setSpeech("Descargando el modelo de voz (una sola vez)…", ready: false, fix: nil)
                try await request.downloadAndInstall()
                guard gen == speechGeneration else { return }
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber],
                                          options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            guard gen == speechGeneration else { return }
            try await analyzer.prepareToAnalyze(in: format)
            guard gen == speechGeneration else { return }
            warmAnalyzer = analyzer
            setSpeech("Voz de Apple en tu Mac · \(name)", ready: true, fix: nil)
        } catch {
            guard gen == speechGeneration else { return }
            // El error de Apple (a veces en inglés o con un código) va al registro, no a la pantalla.
            Metrics.log("speech_prepare_error", ["error": error.localizedDescription])
            // .retry: antes quedaba una ruedita girando para siempre.
            setSpeech("No pude preparar la voz de Apple. Revisa tu conexión a internet y reintenta.", ready: false, fix: .retry)
        }
    }

    /// fn sin la voz lista: si el último intento falló (sin internet, descarga cortada), se reintenta ya en vez de
    /// esperar los 30 s del sondeo. Nunca encima de otro intento ni con cada fn seguido (5 s entre intentos).
    func retrySpeechIfStale() {
        guard speechFix == .retry, !preparingSpeech, Date().timeIntervalSince(lastSpeechTry) > 5 else { return }
        Task { await prepareSpeech() }
    }

    /// Solo asigna lo que cambió: en 14/15 esto corre cada 2 s y asignar lo mismo redibujaba todas las pantallas.
    private func setSpeech(_ status: String, ready: Bool, fix: SpeechFix?) {
        if speechStatus != status { speechStatus = status }
        if speechReady != ready { speechReady = ready }
        if speechFix != fix { speechFix = fix }
    }

    /// macOS 14 y 15: el reconocedor clásico de Apple, sin internet. Necesita su permiso y el idioma
    /// del Dictado descargado (Ajustes del Sistema › Teclado).
    private func prepareLegacySpeech(name: String, gen: Int) async {
        if Self.capturing {
            setSpeech("Voz de Apple en tu Mac · \(name)", ready: true, fix: nil)
            return
        }
        guard SFSpeechRecognizer.authorizationStatus() != .notDetermined || Prefs.onboarded else {
            setSpeech("Permite el reconocimiento de voz de Apple. Funciona sin internet.", ready: false, fix: .permission)
            return
        }
        let authorization = await SpeechSession.speechAuthorization()
        guard gen == speechGeneration else { return }
        guard authorization == .authorized else {
            setSpeech("Falta el permiso de Reconocimiento de voz: actívalo en Ajustes del Sistema › Privacidad y seguridad › Reconocimiento de voz.",
                      ready: false, fix: .permission)
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: Prefs.locale)) else {
            setSpeech("Este idioma no está disponible en tu Mac. Elige otro en Ajustes.", ready: false, fix: .retry)
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            setSpeech("Falta descargar \(name) para usarlo sin internet: activa el Dictado en Ajustes del Sistema › Teclado y elige ese idioma.",
                      ready: false, fix: .dictation)
            return
        }
        setSpeech("Voz de Apple en tu Mac · \(name)", ready: true, fix: nil)
    }

    /// Ya dijiste que no al permiso de voz: el botón lleva a Ajustes del Sistema (macOS no vuelve a preguntar).
    var speechNeedsSettings: Bool {
        speechFix == .permission && SFSpeechRecognizer.authorizationStatus() != .notDetermined
    }

    /// Botón de la guía y del inicio para arreglar la voz en macOS 14 y 15.
    func fixSpeech() {
        switch speechFix {
        case .retry:
            guard !preparingSpeech else { return }
            setSpeech("Reintentando…", ready: false, fix: nil)   // la ruedita en vez de «Reintentar» mientras tanto
            Task { await prepareSpeech() }
        case .permission:
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { _ in Task { @MainActor in await AppModel.shared.prepareSpeech() } }
            } else {
                openSettings("Privacy_SpeechRecognition")
            }
        case .dictation:
            openKeyboardSettings()
        case nil:
            break
        }
    }

    // MARK: - Historial (se guarda en ~/Library/Application Support/Susurro)

    private var historyURL: URL { Paths.history }

    struct Stats {
        var wordsWeek = 0
        var wpm: Int?
        var minutesSaved = 0
    }

    /// Palabras de la semana, velocidad al hablar y tiempo ahorrado frente a escribir (~40 palabras/min).
    /// Salen de las estadísticas (sin límite), no del historial (últimos 200).
    var stats: Stats {
        let all = StatsStore.shared.items
        // Inicio se redibuja seguido (4 veces por segundo mientras baja un modelo): solo se recalcula
        // con dictados nuevos o al cambiar el día.
        let key = "\(all.count)|\(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)"
        if let cache = statsCache, cache.key == key { return cache.value }
        let week = StatsSummary(stats: all, history: [], meetings: [], days: 7)
        let total = StatsSummary(stats: all, history: [], meetings: [], days: nil)
        let value = Stats(wordsWeek: week.words, wpm: total.wpm, minutesSaved: Int(total.savedMinutes.rounded()))
        statsCache = (key, value)
        return value
    }
    private var statsCache: (key: String, value: Stats)?

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let items = try? JSONDecoder().decode([HistoryItem].self, from: data) else { return }
        history = items
    }

    private func addHistory(_ item: HistoryItem) {
        history.insert(item, at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        saveHistory()
    }

    func clearHistory() {
        history = []
        saveHistory()
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) { try? data.write(to: historyURL, options: .atomic) }
    }
}
