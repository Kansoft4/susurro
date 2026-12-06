import AVFoundation
import Foundation

/// Prueba sin interfaz: `Susurro --selftest audio.aiff` transcribe el archivo a velocidad real
/// (como si hablaras), lo corrige con la IA y muestra tiempos.
@MainActor
enum SelfTest {
    static func run(file: String) async {
        Prefs.register()
        let llm = LLMService()
        var t = Date()
        await llm.startup()
        print("IA: \(llm.statusText) (arranque \(fmt(Date().timeIntervalSince(t))) s)")

        guard let audio = try? AVAudioFile(forReading: URL(fileURLWithPath: file)) else {
            print("No pude abrir \(file)"); return
        }
        let session = SpeechSession(locale: Locale(identifier: Prefs.locale), speaker: "Yo")
        session.begin(vocabulary: Prefs.vocabulary)
        let format = audio.processingFormat
        let chunk: AVAudioFrameCount = 1024
        while audio.framePosition < audio.length {
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { break }
            try? audio.read(into: buf, frameCount: chunk)
            if buf.frameLength == 0 { break }
            session.feed(buf)
            try? await Task.sleep(for: .seconds(Double(buf.frameLength) / format.sampleRate))
        }
        t = Date()
        let raw = await session.finish().map(\.text).joined(separator: " ")
        let asr = Date().timeIntervalSince(t)
        if let e = session.error { print("Error de voz: \(e)") }
        print("VOZ  (\(fmt(asr)) s tras soltar): \(raw)")
        t = Date()
        let (clean, usedAI) = await llm.clean(raw)
        print("FINAL (\(usedAI ? "IA" : "sin IA") \(fmt(Date().timeIntervalSince(t))) s): \(clean)")
        print("TOTAL desde que sueltas fn: \(fmt(asr + Date().timeIntervalSince(t))) s")
        if CommandLine.arguments.contains("--keep") == false { await llm.shutdown() }
    }

    static func summary(file: String) async {
        Prefs.register()
        let llm = LLMService()
        await llm.startup()
        let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
        let t = Date()
        let s = await llm.summarize(text) ?? "(sin resumen)"
        print("RESUMEN (\(fmt(Date().timeIntervalSince(t))) s, \(text.count) caracteres):\n\(s)")
        if CommandLine.arguments.contains("--keep") == false { await llm.shutdown() }
    }

    static func cleanText(file: String) async {
        Prefs.register()
        let llm = LLMService()
        await llm.startup()
        let lines = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        for line in lines where !line.isEmpty {
            let t0 = Date()
            let (out, usedAI) = await llm.clean(line)
            print("[\(fmt(Date().timeIntervalSince(t0))) s \(usedAI ? "IA" : "original")] \(out)")
        }
        if CommandLine.arguments.contains("--keep") == false { await llm.shutdown() }
    }

    /// `Susurro --mic-latency`: cuánto tarda el micrófono en entregar audio tras "presionar fn".
    static func micLatency() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        Prefs.register()
        print("Micrófono elegido: \(Microphone.shared.currentName)")
        Microphone.shared.warmUp()
        try? await Task.sleep(for: .seconds(1.5))
        for i in 1...4 {
            let t0 = Date()
            let first = AsyncStream.makeStream(of: Double.self)
            let mic = MicCapture()
            var sent = false
            mic.onBuffer = { _ in
                if !sent { sent = true; first.continuation.yield(Date().timeIntervalSince(t0)) }
            }
            mic.onError = { print("error: \($0)") }
            mic.start()
            let returned = Date().timeIntervalSince(t0)
            var latency = -1.0
            for await v in first.stream { latency = v; break }
            mic.stop()
            print("Intento \(i): la app sigue libre a los \(Int(returned * 1000)) ms · primer audio a los \(Int(latency * 1000)) ms")
            try? await Task.sleep(for: .seconds(0.8))
        }
    }

    /// `Susurro --hud-demo [idle|hover|hoverMeeting|listening|handsFree|processing|message]`:
    /// muestra la píldora sin hablar (para revisar el diseño o hacer capturas).
    static func hudDemo(only: String?) async {
        Prefs.register()
        let hud = HUD.shared
        let states = only.map { [$0] } ?? ["idle", "hover", "hoverMeeting", "listening", "handsFree", "processing", "message"]
        let seconds = only == nil ? 2.5 : 25.0
        for state in states {
            switch state {
            case "idle": hud.hide()
            case "hover": hud.debugHover(.dictate)
            case "hoverMeeting": hud.debugHover(.meeting)
            case "handsFree": hud.show(.handsFree)
            case "processing": hud.show(.processing)
            case "message": hud.show(.message("No escuché nada"))
            default: hud.show(.listening)
            }
            let steps = Int(seconds / 0.025)
            for i in 0..<steps {
                let speech = max(0, sin(Double(i) * 0.09)) * (0.6 + 0.4 * sin(Double(i) * 0.7))
                hud.push(level: Float(speech))
                try? await Task.sleep(for: .seconds(0.025))
            }
        }
    }

    private static func fmt(_ d: Double) -> String { String(format: "%.2f", d) }
}
