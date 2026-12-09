import AVFoundation
import Speech

struct Segment: Identifiable, Hashable, Codable {
    var id = UUID()
    var speaker: String
    var start: Double
    var text: String
}

/// Una transcripción en curso con el reconocimiento de voz de Apple (en el Mac, sin internet).
/// - macOS 26: SpeechAnalyzer, el modelo nuevo de Apple (más preciso).
/// - macOS 14 y 15: SFSpeechRecognizer en modo sin internet, el reconocedor clásico.
/// Recibe audio desde cualquier hilo con `feed`, aunque el reconocedor aún se esté preparando.
final class SpeechSession: @unchecked Sendable {
    let locale: Locale
    let speaker: String
    /// Se llama en el hilo principal con (frases finales, texto provisional).
    var onChange: (@MainActor ([Segment], String) -> Void)?
    /// Se llama (en cualquier hilo) cuando el reconocedor quedó listo para recibir audio.
    var onReady: (() -> Void)?

    private let raw: AsyncStream<AVAudioPCMBuffer>
    private let rawInput: AsyncStream<AVAudioPCMBuffer>.Continuation
    private var analyzer: AnyObject?          // SpeechAnalyzer (macOS 26)
    private var legacyRequest: LegacyRequest? // SFSpeechRecognizer (macOS 14 y 15)
    private var startTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?
    private var resultsTask: Task<Void, Never>?
    private let lock = NSLock()
    private var finals: [Segment] = []
    private var volatileText = ""
    private(set) var error: Error?

    /// ¿Usa el reconocedor clásico? En macOS 14 y 15 siempre; `SUSURRO_LEGACY_SPEECH=1` lo fuerza para probarlo.
    static var usesLegacy: Bool {
        if ProcessInfo.processInfo.environment["SUSURRO_LEGACY_SPEECH"] != nil { return true }
        if #available(macOS 26, *) { return false }
        return true
    }

    init(locale: Locale, speaker: String) {
        self.locale = locale
        self.speaker = speaker
        (raw, rawInput) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self, bufferingPolicy: .unbounded)
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        if let copy = Self.deepCopy(buffer) { rawInput.yield(copy) }
    }

    func begin(vocabulary: [String]) {
        startTask = Task { [weak self] in
            guard let self else { return }
            do {
                if Self.usesLegacy {
                    try await self.startLegacy(vocabulary: vocabulary)
                } else if #available(macOS 26, *) {
                    try await self.startModern(vocabulary: vocabulary)
                }
                self.onReady?()
            } catch {
                self.error = error
            }
        }
    }

    // MARK: - macOS 26: SpeechAnalyzer

    @available(macOS 26, *)
    private func startModern(vocabulary: [String]) async throws {
        // El preset normal (sin resultados provisionales) es más preciso y no corta la última palabra;
        // igual entrega el texto ~0,1 s después de soltar fn.
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Self.failure("Formato de audio no soportado")
        }
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary
            try? await analyzer.setContext(context)
        }

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    self?.record(text, start: result.range.start.seconds, isFinal: result.isFinal)
                }
            } catch {}
        }

        let (inputs, inputBuilder) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let rawStream = raw
        pumpTask = Task.detached(priority: .userInitiated) {
            var converter: AVAudioConverter?
            for await buffer in rawStream {
                guard let out = Self.convert(buffer, to: format, reusing: &converter) else { continue }
                inputBuilder.yield(AnalyzerInput(buffer: out))
            }
            // Medio segundo de silencio al final: ayuda a que la última palabra no se pierda
            // cuando sueltas fn justo al terminar de hablar.
            if let silence = Self.silence(format, seconds: 0.5) { inputBuilder.yield(AnalyzerInput(buffer: silence)) }
            inputBuilder.finish()
        }

        try await analyzer.start(inputSequence: inputs)
        self.analyzer = analyzer
    }

    // MARK: - macOS 14 y 15: SFSpeechRecognizer sin internet

    private func startLegacy(vocabulary: [String]) async throws {
        guard await Self.speechAuthorization() == .authorized else {
            throw Self.failure("Falta el permiso de Reconocimiento de voz (Ajustes del Sistema › Privacidad y seguridad)")
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale) else { throw Self.failure("Este idioma no está disponible") }
        guard recognizer.supportsOnDeviceRecognition else {
            throw Self.failure("Falta el idioma sin internet: activa el Dictado en Ajustes del Sistema › Teclado")
        }
        let rawStream = raw
        // El audio largo (reuniones) se parte en tramos de ~1 minuto: el reconocedor clásico rinde mejor así.
        let maxSeconds = 55.0
        pumpTask = Task.detached(priority: .userInitiated) { [weak self] in
            var converter: AVAudioConverter?
            var request: LegacyRequest?
            var offset = 0.0, fed = 0.0
            for await buffer in rawStream {
                guard let self else { return }
                if request == nil {
                    let start = offset
                    request = LegacyRequest(recognizer: recognizer, vocabulary: vocabulary) { [weak self] text, t, final in
                        self?.record(text, start: start + t, isFinal: final)
                    }
                    self.legacyRequest = request
                }
                guard let r = request, let out = Self.convert(buffer, to: r.format, reusing: &converter) else { continue }
                r.append(out)
                fed += Double(out.frameLength) / out.format.sampleRate
                if fed >= maxSeconds {
                    await r.end()
                    offset += fed
                    fed = 0
                    request = nil
                }
            }
            if let r = request {
                if let silence = Self.silence(r.format, seconds: 0.4) { r.append(silence) }
                await r.end()
            }
        }
    }

    static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let status = SFSpeechRecognizer.authorizationStatus()
        guard status == .notDetermined else { return status }
        return await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
    }

    // MARK: - Resultados

    private func record(_ rawText: String, start: Double, isFinal: Bool) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if ProcessInfo.processInfo.environment["SUSURRO_DEBUG"] != nil {
            print("  [\(isFinal ? "final" : "vol")] \(String(format: "%.2f", start)) \(text)")
        }
        lock.lock()
        if isFinal {
            if !text.isEmpty {
                finals.append(Segment(speaker: speaker, start: start.isFinite ? start : 0, text: text))
            }
            volatileText = ""
        } else {
            volatileText = text
        }
        let snapshot = finals, live = volatileText
        lock.unlock()
        if let cb = onChange {
            DispatchQueue.main.async { MainActor.assumeIsolated { cb(snapshot, live) } }
        }
    }

    /// Termina de escuchar y devuelve todas las frases.
    func finish() async -> [Segment] {
        rawInput.finish()
        await startTask?.value
        await pumpTask?.value
        if #available(macOS 26, *), let analyzer = analyzer as? SpeechAnalyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        await resultsTask?.value
        return lock.withLock {
            var out = finals
            if !volatileText.isEmpty {
                out.append(Segment(speaker: speaker, start: (finals.last?.start ?? 0) + 1, text: volatileText))
            }
            return out
        }
    }

    func cancel() async {
        rawInput.finish()
        await startTask?.value
        if #available(macOS 26, *), let analyzer = analyzer as? SpeechAnalyzer {
            await analyzer.cancelAndFinishNow()
        }
        legacyRequest?.cancel()
        resultsTask?.cancel()
    }

    // MARK: - Audio

    private static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat,
                                reusing converter: inout AVAudioConverter?) -> AVAudioPCMBuffer? {
        if converter == nil || converter?.inputFormat != buffer.format || converter?.outputFormat != format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.downmix = true
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, out.frameLength > 0 else { return nil }
        return out
    }

    private static func silence(_ format: AVAudioFormat, seconds: Double) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * seconds)) else { return nil }
        buffer.frameLength = buffer.frameCapacity
        for b in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            if let p = b.mData { memset(p, 0, Int(b.mDataByteSize)) }
        }
        return buffer
    }

    static func deepCopy(_ src: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard src.frameLength > 0,
              let dst = AVAudioPCMBuffer(pcmFormat: src.format, frameCapacity: src.frameLength) else { return nil }
        dst.frameLength = src.frameLength
        let s = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: src.audioBufferList))
        let d = UnsafeMutableAudioBufferListPointer(dst.mutableAudioBufferList)
        for i in 0..<min(s.count, d.count) {
            guard let sp = s[i].mData, let dp = d[i].mData else { continue }
            let bytes = min(s[i].mDataByteSize, d[i].mDataByteSize)
            memcpy(dp, sp, Int(bytes))
            d[i].mDataByteSize = bytes
        }
        return dst
    }

    static func failure(_ message: String) -> NSError {
        NSError(domain: "Susurro", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// Un tramo de audio para el reconocedor clásico (SFSpeechRecognizer, sin internet).
private final class LegacyRequest: @unchecked Sendable {
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var finished = false
    private var waiter: CheckedContinuation<Void, Never>?

    var format: AVAudioFormat { request.nativeAudioFormat }

    init(recognizer: SFSpeechRecognizer, vocabulary: [String], onResult: @escaping (String, Double, Bool) -> Void) {
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.contextualStrings = vocabulary
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            if let result {
                let start = result.bestTranscription.segments.first?.timestamp ?? 0
                onResult(result.bestTranscription.formattedString, start, result.isFinal)
            }
            if error != nil || result?.isFinal == true { self?.markDone() }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }

    /// Cierra el tramo y espera el texto final (máximo 4 s).
    func end() async {
        request.endAudio()
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            self?.markDone()
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let done = lock.withLock { () -> Bool in
                if finished { return true }
                waiter = c
                return false
            }
            if done { c.resume() }
        }
        timeout.cancel()
    }

    func cancel() {
        task?.cancel()
        markDone()
    }

    private func markDone() {
        let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            finished = true
            defer { waiter = nil }
            return waiter
        }
        c?.resume()
    }
}
