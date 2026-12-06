import AVFoundation
import Speech

struct Segment: Identifiable, Hashable, Codable {
    var id = UUID()
    var speaker: String
    var start: Double
    var text: String
}

/// Una transcripción en curso con el modelo de voz de Apple (en el Mac, sin internet).
/// Recibe audio desde cualquier hilo con `feed`, aunque el analizador aún se esté preparando.
final class SpeechSession: @unchecked Sendable {
    let locale: Locale
    let speaker: String
    /// Se llama en el hilo principal con (frases finales, texto provisional).
    var onChange: (@MainActor ([Segment], String) -> Void)?

    private let raw: AsyncStream<AVAudioPCMBuffer>
    private let rawInput: AsyncStream<AVAudioPCMBuffer>.Continuation
    private var analyzer: SpeechAnalyzer?
    private var startTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?
    private var resultsTask: Task<Void, Never>?
    private let lock = NSLock()
    private var finals: [Segment] = []
    private var volatileText = ""
    private(set) var error: Error?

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
            do { try await self?.start(vocabulary: vocabulary) } catch { self?.error = error }
        }
    }

    private func start(vocabulary: [String]) async throws {
        // El preset normal (sin resultados provisionales) es más preciso y no corta la última palabra;
        // igual entrega el texto ~0,1 s después de soltar fn.
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw NSError(domain: "Susurro", code: 1, userInfo: [NSLocalizedDescriptionKey: "Formato de audio no soportado"])
        }
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary
            try? await analyzer.setContext(context)
        }

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results { self?.handle(result) }
            } catch {}
        }

        let (inputs, inputBuilder) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let rawStream = raw
        pumpTask = Task.detached(priority: .userInitiated) {
            var converter: AVAudioConverter?
            for await buffer in rawStream {
                if converter == nil || converter?.inputFormat != buffer.format {
                    converter = AVAudioConverter(from: buffer.format, to: format)
                    converter?.downmix = true
                    converter?.primeMethod = .none
                }
                guard let converter, let out = Self.convert(buffer, with: converter, to: format) else { continue }
                inputBuilder.yield(AnalyzerInput(buffer: out))
            }
            // Medio segundo de silencio al final: ayuda a que la última palabra no se pierda
            // cuando sueltas fn justo al terminar de hablar.
            if let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * 0.5)) {
                silence.frameLength = silence.frameCapacity
                let list = UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList)
                for b in list { if let p = b.mData { memset(p, 0, Int(b.mDataByteSize)) } }
                inputBuilder.yield(AnalyzerInput(buffer: silence))
            }
            inputBuilder.finish()
        }

        try await analyzer.start(inputSequence: inputs)
        self.analyzer = analyzer
    }

    private func handle(_ result: SpeechTranscriber.Result) {
        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        if ProcessInfo.processInfo.environment["SUSURRO_DEBUG"] != nil {
            print("  [\(result.isFinal ? "final" : "vol")] \(String(format: "%.2f", result.range.start.seconds))-\(String(format: "%.2f", result.range.end.seconds)) \(text)")
        }
        let start = result.range.start.seconds
        lock.lock()
        if result.isFinal {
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
        if let analyzer { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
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
        await analyzer?.cancelAndFinishNow()
        resultsTask?.cancel()
    }

    // MARK: - Audio

    private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter,
                                to format: AVAudioFormat) -> AVAudioPCMBuffer? {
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
}
