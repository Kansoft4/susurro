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
    let claude = ClaudeConnector()
    private let keys = FnKeyMonitor()

    @Published var micOK = false
    @Published var axOK = false
    @Published var keysActive = false
    @Published var speechStatus = "Preparando el reconocimiento de voz…"
    @Published var speechReady = false
    @Published var history: [HistoryItem] = []
    @Published var wisprRunning = false
    @Published var fnKeyAction = 0   // 0 = "No hacer nada" en Ajustes > Teclado

    private var pollTimer: Timer?
    private var warmAnalyzer: SpeechAnalyzer?
    private var started = false

    func startup() {
        guard !started else { return }
        started = true
        Prefs.register()
        loadHistory()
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
        if !axOK { requestAccessibility() }
        startKeysIfPossible()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            Task { @MainActor in
                AppModel.shared.refreshSystemState()
                AppModel.shared.startKeysIfPossible()
            }
        }
        Task { await prepareSpeech() }
        Task { await llm.startup() }
        claude.refresh()
        MeetingStore.shared.reload()
        HUD.shared.onDictate = { AppModel.shared.dictation.toggleFromPill() }
        HUD.shared.onMeeting = { AppModel.shared.toggleMeeting() }
        HUD.shared.hide()
    }

    func shutdown() async {
        pollTimer?.invalidate()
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
        guard axOK, !keys.isRunning else { return }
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
            let name = Prefs.locales.first { $0.id == Prefs.locale }?.name ?? Prefs.locale
            speechStatus = "Voz de Apple en tu Mac · \(name)"
            speechReady = true
        } catch {
            speechStatus = "Error con el modelo de voz: \(error.localizedDescription)"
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
    var stats: Stats {
        var s = Stats()
        let weekAgo = Date().addingTimeInterval(-7 * 86_400)
        var words = 0, seconds = 0.0, saved = 0.0
        for item in history {
            let w = item.wordCount
            if item.date > weekAgo { s.wordsWeek += w }
            if let a = item.audioSeconds, a > 0.8 {
                words += w
                seconds += a
                saved += Double(w) / 40 - a / 60
            }
        }
        if seconds > 3 { s.wpm = Int(Double(words) / seconds * 60) }
        s.minutesSaved = max(0, Int(saved.rounded()))
        return s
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
