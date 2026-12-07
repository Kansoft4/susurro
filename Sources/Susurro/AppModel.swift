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
    @Published var axOK = false
    @Published var keysActive = false
    @Published var speechStatus = "Preparando el reconocimiento de voz…"
    @Published var speechReady = false
    /// macOS 14 y 15: qué falta para que la voz funcione (permiso o idioma sin internet).
    @Published var speechFix: SpeechFix?
    enum SpeechFix { case permission, dictation }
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
        refreshSystemState()
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                Task { @MainActor in
                    AppModel.shared.micOK = ok
                    if ok { Microphone.shared.warmUp() }
                }
            }
        } else if micOK {
            Microphone.shared.warmUp()   // deja el micrófono listo para arrancar al instante
        }
        if !axOK && !Self.capturing { requestAccessibility() }
        startKeysIfPossible()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            Task { @MainActor in
                AppModel.shared.refreshSystemState()
                AppModel.shared.startKeysIfPossible()
                if AppModel.shared.speechFix != nil { await AppModel.shared.prepareSpeech() }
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
        ai.refresh()
        MeetingStore.shared.reload()
        HUD.shared.onDictate = { AppModel.shared.dictation.toggleFromPill() }
        HUD.shared.onMeeting = { AppModel.shared.toggleMeeting() }
        HUD.shared.hide()
    }

    func shutdown() async {
        pollTimer?.invalidate()
        metricsTimer?.invalidate()
        Metrics.log("app_quit", ["memory_gb": currentMemoryGB() ?? 0])
        keys.stop()
        if meeting.isRecording { await meeting.stop(summarize: false) }
        warmAnalyzer = nil
        await llm.shutdown()
    }

    // MARK: - Permisos y avisos

    func refreshSystemState() {
        micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        axOK = AXIsProcessTrusted()
        keysActive = keys.isRunning
        wisprRunning = NSWorkspace.shared.runningApplications.contains {
            ($0.bundleIdentifier ?? "").lowercased().contains("wispr") || ($0.localizedName ?? "").lowercased().contains("wispr")
        }
        fnKeyAction = UserDefaults(suiteName: "com.apple.HIToolbox")?.integer(forKey: "AppleFnUsageType") ?? 0
        if Self.capturing {   // capturas de demo: la app ya configurada
            micOK = true
            axOK = true
            keysActive = true
        }
    }

    /// ⌥M o el botón de la píldora: empieza o termina la reunión.
    func toggleMeeting() {
        if meeting.isRecording {
            Task { await meeting.stop() }
        } else if !meeting.isFinishing {
            meeting.start()
        }
    }

    func requestMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                Task { @MainActor in AppModel.shared.micOK = ok }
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

    private func startKeysIfPossible() {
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
        keysActive = keys.start()
    }

    // MARK: - Voz

    func prepareSpeech() async {
        speechReady = false
        speechFix = nil
        let name = Prefs.locales.first { $0.id == Prefs.locale }?.name ?? Prefs.locale
        if SpeechSession.usesLegacy {
            await prepareLegacySpeech(name: name)
            return
        }
        guard #available(macOS 26, *) else { return }
        let locale = Locale(identifier: Prefs.locale)
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                speechStatus = "Descargando el modelo de voz (una sola vez)…"
                try await request.downloadAndInstall()
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber],
                                          options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            try await analyzer.prepareToAnalyze(in: format)
            warmAnalyzer = analyzer
            speechStatus = "Voz de Apple en tu Mac · \(name)"
            speechReady = true
        } catch {
            speechStatus = "Error con el modelo de voz: \(error.localizedDescription)"
        }
    }

    /// macOS 14 y 15: el reconocedor clásico de Apple, sin internet. Necesita su permiso y el idioma
    /// del Dictado descargado (Ajustes del Sistema › Teclado).
    private func prepareLegacySpeech(name: String) async {
        if Self.capturing {
            speechStatus = "Voz de Apple en tu Mac · \(name)"
            speechReady = true
            return
        }
        guard SFSpeechRecognizer.authorizationStatus() != .notDetermined || Prefs.onboarded else {
            speechStatus = "Permite el reconocimiento de voz de Apple. Funciona sin internet."
            speechFix = .permission
            return
        }
        guard await SpeechSession.speechAuthorization() == .authorized else {
            speechStatus = "Falta el permiso de Reconocimiento de voz"
            speechFix = .permission
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: Prefs.locale)) else {
            speechStatus = "Este idioma no está disponible en tu Mac"
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            speechStatus = "Falta descargar \(name) para usarlo sin internet: activa el Dictado en Ajustes del Sistema › Teclado y elige ese idioma."
            speechFix = .dictation
            return
        }
        speechStatus = "Voz de Apple en tu Mac · \(name)"
        speechReady = true
    }

    /// Botón de la guía y del inicio para arreglar la voz en macOS 14 y 15.
    func fixSpeech() {
        switch speechFix {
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
        let week = StatsSummary(stats: all, history: [], meetings: [], days: 7)
        let total = StatsSummary(stats: all, history: [], meetings: [], days: nil)
        return Stats(wordsWeek: week.words, wpm: total.wpm, minutesSaved: Int(total.savedMinutes.rounded()))
    }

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
        if let data = try? JSONEncoder().encode(history) { try? data.write(to: historyURL) }
    }
}
