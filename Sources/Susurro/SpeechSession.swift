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
    /// Dónde empieza lo provisional (en el reconocedor clásico, el tramo entero): ahí va si pasa a definitivo.
    private var volatileStart = 0.0
    /// El primer error del reconocedor a mitad de camino (antes se perdía y solo se veía «No escuché nada»).
    private var lateError: Error?
    private(set) var error: Error?
    /// Detalle técnico de por qué no salió texto, para las métricas (no se muestra).
    private(set) var diagnostic: String?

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

    /// `install`: si falta la voz de este idioma, ¿la descarga aquí? Solo la prueba de la terminal:
    /// un dictado o una reunión no esperan minutos una descarga (la hace AppModel.prepareSpeech).
    func begin(vocabulary: [String], install: Bool = true) {
        startTask = Task { [weak self] in
            guard let self else { return }
            do {
                if Self.usesLegacy {
                    try await self.startLegacy(vocabulary: vocabulary)
                } else if #available(macOS 26, *) {
                    try await self.startModern(vocabulary: vocabulary, install: install)
                }
                self.onReady?()
            } catch {
                // Sin reconocedor nadie lee el audio: se deja de guardar en vez de acumular GB en una reunión.
                self.rawInput.finish()
                self.error = error
            }
        }
    }

    // MARK: - macOS 26: SpeechAnalyzer

    @available(macOS 26, *)
    private func startModern(vocabulary: [String], install: Bool) async throws {
        // El preset normal (sin resultados provisionales) es más preciso y no corta la última palabra;
        // igual entrega el texto ~0,1 s después de soltar fn.
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if install {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        } else {
            // Nunca se espera una descarga aquí: la píldora se quedaba en «Puliendo…» minutos o para siempre.
            let status = await AssetInventory.status(forModules: [transcriber])
            if status != .installed {
                // Puede estar en el Mac pero sin reservar para Susurro («supported»): la solicitud lo resuelve
                // sin descargar nada. Si devuelve algo, de verdad falta bajarla.
                if status == .downloading { throw Self.preparing }
                if try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) != nil { throw Self.preparing }
            }
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Self.failure("Este formato de audio no es compatible")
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
            } catch {
                if !(error is CancellationError) { self?.noteError(error) }
            }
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

        do {
            try await analyzer.start(inputSequence: inputs)
        } catch {
            // Nadie va a cerrar los resultados ni a leer lo que bombea la bomba: se cierran aquí,
            // si no, finish() los esperaba para siempre.
            inputBuilder.finish()
            resultsTask?.cancel()
            throw error
        }
        self.analyzer = analyzer
    }

    // MARK: - macOS 14 y 15: SFSpeechRecognizer sin internet

    private func startLegacy(vocabulary: [String]) async throws {
        guard await Self.speechAuthorization() == .authorized else {
            throw Self.failure("Falta el permiso de Reconocimiento de voz (Ajustes del Sistema › Privacidad y seguridad)",
                               short: "Falta el permiso de Reconocimiento de voz")
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale) else { throw Self.failure("Este idioma no está disponible") }
        guard recognizer.supportsOnDeviceRecognition else {
            throw Self.failure("Falta el idioma sin internet: activa el Dictado en Ajustes del Sistema › Teclado",
                               short: "Activa el Dictado en Ajustes › Teclado")
        }
        let rawStream = raw
        // El audio largo (reuniones) se parte en tramos de ~1 minuto: el reconocedor clásico rinde mejor así.
        // Se corta en una pausa para no partir una palabra; a los 58 s se corta igual.
        let minSeconds = 50.0, maxSeconds = 58.0
        pumpTask = Task.detached(priority: .userInitiated) { [weak self] in
            var converter: AVAudioConverter?
            var request: LegacyRequest?
            var offset = 0.0, fed = 0.0, quiet = 0.0
            for await buffer in rawStream {
                guard let self else { return }
                if request == nil {
                    let start = offset
                    let r = LegacyRequest(recognizer: recognizer, vocabulary: vocabulary, onResult: { [weak self] text, t, final in
                        self?.record(text, start: start + t, isFinal: final)
                    }, onError: { [weak self] error in
                        self?.noteError(error)
                    })
                    request = r
                    // cancel() lo lee desde otra tarea.
                    self.lock.withLock { self.legacyRequest = r }
                }
                guard let r = request, let out = Self.convert(buffer, to: r.format, reusing: &converter) else { continue }
                r.append(out)
                fed += Double(out.frameLength) / out.format.sampleRate
                // 0,12 ≈ −50 dB: por debajo es una pausa.
                let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
                quiet = MicCapture.level(buffer) < 0.12 ? quiet + seconds : 0
                if fed >= maxSeconds || (fed >= minSeconds && quiet >= 0.3) {
                    await r.end()
                    self.keepVolatile(start: offset)   // si el final de este tramo no llegó a tiempo, no se pierde
                    offset += fed
                    fed = 0
                    quiet = 0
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

    /// macOS 14 y 15: al cerrar un tramo de ~1 minuto, lo que quedó solo como provisional pasa a definitivo
    /// (antes el primer resultado del tramo siguiente lo pisaba y ese pedazo desaparecía).
    /// Va en su hora real (donde empezó lo provisional) y nunca antes del tramo `start`: en una reunión
    /// se ordena por hora junto a lo que dijeron los demás.
    private func keepVolatile(start: Double) {
        lock.lock()
        let pending = volatileText.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = false
        if !pending.isEmpty {
            finals.append(Segment(speaker: speaker, start: max(start, volatileStart), text: pending))
            volatileText = ""
            changed = true
        }
        let snapshot = finals
        lock.unlock()
        if changed, let cb = onChange {
            DispatchQueue.main.async { MainActor.assumeIsolated { cb(snapshot, "") } }
        }
    }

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
            volatileStart = start.isFinite ? start : 0
        }
        let snapshot = finals, live = volatileText
        lock.unlock()
        if let cb = onChange {
            DispatchQueue.main.async { MainActor.assumeIsolated { cb(snapshot, live) } }
        }
    }

    /// Errores que no dicen nada: los cancelamos nosotros o simplemente no hubo voz.
    private func noteError(_ error: Error) {
        let e = error as NSError
        if e.domain == "kAFAssistantErrorDomain", e.code == 216 || e.code == 1110 { return }
        if e.domain == "kLSRErrorDomain", e.code == 301 { return }
        lock.withLock { if lateError == nil { lateError = error } }
    }

    /// Termina de escuchar y devuelve todas las frases.
    func finish() async -> [Segment] {
        rawInput.finish()
        await startTask?.value
        await pumpTask?.value
        if #available(macOS 26, *), let analyzer = analyzer as? SpeechAnalyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        // Si el reconocedor falla por dentro, sus resultados nunca se cierran (comprobado): se espera
        // máximo 5 s y se cancelan, que sí cierra el `for try await`.
        let results = resultsTask
        let stopper = Task {
            try? await Task.sleep(for: .seconds(5))
            results?.cancel()
        }
        await results?.value
        stopper.cancel()
        let (out, late) = lock.withLock { () -> ([Segment], Error?) in
            var out = finals
            if !volatileText.isEmpty {
                out.append(Segment(speaker: speaker, start: volatileStart, text: volatileText))
            }
            return (out, lateError)
        }
        if out.isEmpty, error == nil, let late {
            let e = late as NSError
            diagnostic = "\(e.domain) \(e.code): \(e.localizedDescription)"
            // Solo los casos conocidos se le muestran a la persona, con un texto que diga qué hacer.
            if e.domain == "kLSRErrorDomain", e.code == 201 {
                error = Self.failure("La voz de Apple necesita el Dictado: actívalo en Ajustes del Sistema › Teclado",
                                     short: "Activa el Dictado en Ajustes › Teclado")
            }
        }
        return out
    }

    func cancel() async {
        rawInput.finish()
        await startTask?.value
        if #available(macOS 26, *), let analyzer = analyzer as? SpeechAnalyzer {
            await analyzer.cancelAndFinishNow()
        }
        let request = lock.withLock { legacyRequest }
        request?.cancel()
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

    /// `short`: la versión que cabe en la píldora (si no, se usa el mensaje entero).
    static func failure(_ message: String, short: String? = nil) -> NSError {
        var info: [String: Any] = [NSLocalizedDescriptionKey: message]
        if let short { info[shortKey] = short }
        return NSError(domain: "Susurro", code: 1, userInfo: info)
    }

    private static let shortKey = "SusurroShort"

    private static var preparing: NSError {
        failure("La voz se está preparando. Vuelve a intentarlo en un rato.", short: "Preparando la voz · vuelve a intentarlo")
    }

    /// El aviso corto para la píldora cuando el error es uno nuestro, redactado para decir qué hacer
    /// (activar el Dictado, esperar a la voz). nil con los de Apple: esos solo van al registro.
    var hint: String? {
        guard let e = error as NSError?, e.domain == "Susurro" else { return nil }
        return e.userInfo[Self.shortKey] as? String ?? e.localizedDescription
    }
}

/// Un tramo de audio para el reconocedor clásico (SFSpeechRecognizer, sin internet).
private final class LegacyRequest: @unchecked Sendable {
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var finished = false
    private var waiter: CheckedContinuation<Void, Never>?
    /// Lo cancelamos nosotros (Esc o el plazo de `end`): su error no es un problema de la voz.
    private var cancelledByUs = false

    var format: AVAudioFormat { request.nativeAudioFormat }

    init(recognizer: SFSpeechRecognizer, vocabulary: [String],
         onResult: @escaping (String, Double, Bool) -> Void, onError: @escaping (Error) -> Void) {
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.contextualStrings = vocabulary
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            if let result {
                if result.isFinal {
                    // El final trae el tramo entero: se parte en las pausas para que en una reunión
                    // cada turno quede con su hora y no en bloques de un minuto.
                    for (text, start) in Self.phrases(result.bestTranscription) { onResult(text, start, true) }
                } else {
                    let start = result.bestTranscription.segments.first?.timestamp ?? 0
                    onResult(result.bestTranscription.formattedString, start, false)
                }
            }
            // Si el tramo ya no existe, nadie lo espera: un error tardío suyo no importa.
            guard let self else { return }
            if let error, !self.lock.withLock({ self.cancelledByUs }) { onError(error) }
            if error != nil || result?.isFinal == true { self.markDone() }
        }
    }

    /// Frases separadas por pausas de más de 1 s, con la hora de su primera palabra.
    /// Cada frase empieza en el último espacio antes de su primera palabra: así ¿ y ¡ quedan con
    /// su frase y el punto con la anterior. Sin tiempos útiles queda una sola, como antes.
    private static func phrases(_ transcription: SFTranscription) -> [(String, Double)] {
        let full = transcription.formattedString as NSString
        let segments = transcription.segments
        let whole = [(transcription.formattedString, segments.first?.timestamp ?? 0)]
        guard segments.count > 1, segments.contains(where: { $0.timestamp > 0 }) else { return whole }
        var firsts = [0]
        for i in 1..<segments.count {
            let prev = segments[i - 1]
            if segments[i].timestamp - (prev.timestamp + prev.duration) > 1.0 { firsts.append(i) }
        }
        guard firsts.count > 1 else { return whole }
        var cuts = [0]
        for i in firsts.dropFirst() {
            let location = min(segments[i].substringRange.location, full.length)
            let space = full.range(of: " ", options: .backwards, range: NSRange(location: 0, length: location))
            cuts.append(max(cuts[cuts.count - 1], space.location == NSNotFound ? location : space.location))
        }
        cuts.append(full.length)
        var out: [(String, Double)] = []
        for (k, i) in firsts.enumerated() {
            let range = NSRange(location: cuts[k], length: cuts[k + 1] - cuts[k])
            let text = full.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { out.append((text, segments[i].timestamp)) }
        }
        return out.isEmpty ? whole : out
    }

    func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }

    /// Cierra el tramo y espera el texto final (máximo 4 s).
    func end() async {
        request.endAudio()
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            self?.lock.withLock { self?.cancelledByUs = true }
            self?.task?.cancel()   // que no llegue un final tarde y repita lo que ya se guardó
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
        lock.withLock { cancelledByUs = true }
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
