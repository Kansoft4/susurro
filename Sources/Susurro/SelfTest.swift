import AppKit
import AVFoundation
import Foundation

/// Prueba sin interfaz: `Susurro --selftest audio.aiff` transcribe el archivo a velocidad real
/// (como si hablaras), lo corrige con la IA y muestra tiempos.
@MainActor
enum SelfTest {
    static func run(file: String) async {
        setvbuf(stdout, nil, _IOLBF, 0)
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
        let (clean, usedAI, _) = await llm.clean(raw)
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

    /// `Susurro --cleantest frases.txt|pruebas.tsv [--model ruta.gguf] [--out resultados.tsv] [--vocab]`
    /// Con un .tsv (dictado ⇥ esperado [⇥ categoría]) compara palabra por palabra y da aciertos
    /// (en total y por categoría), tiempos y memoria. Con `--out`, guarda el detalle de cada caso.
    /// Sin tu Diccionario (así el resultado se compara entre Macs y días), salvo con `--vocab`.
    static func cleanText(file: String) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        Prefs.register()
        Metrics.off = true
        if !CommandLine.arguments.contains("--vocab") { Prefs.dictionaryOverride = "" }
        let llm = LLMService()
        let t = Date()
        await llm.startup()
        print("IA: \(llm.statusText) · carga \(fmt(Date().timeIntervalSince(t))) s · corrección \(Prefs.correction == .full ? "Completo" : "Mínimo") (cámbiala con --correction light|full)")
        // Por líneas de cualquier tipo: un .tsv exportado de Excel o Numbers trae \r\n, que en Swift es un
        // solo carácter y con split("\n") dejaba todo el archivo en un caso.
        let lines = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").components(separatedBy: .newlines)
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        var ok = 0, okAI = 0, withAI = 0, rejected = 0, graded = 0
        var times: [Double] = []
        var byCategory: [String: (ok: Int, total: Int)] = [:]
        var rows = ["entrada\tsalida\tesperado\tacierto\tsegundos\tfreno\tcategoria"]
        for line in lines {
            let cols = line.components(separatedBy: "\t")
            let input = cols[0]
            let expected = cols.count > 1 ? cols[1].components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespaces) } : []
            let category = cols.count > 2 ? cols[2].trimmingCharacters(in: .whitespaces) : ""
            let t0 = Date()
            let (out, usedAI, outcome) = await llm.clean(input)
            let dt = Date().timeIntervalSince(t0)
            let needed = Prefs.engine != .off
            if needed { withAI += 1; times.append(dt) }
            if llm.lastRejected != nil { rejected += 1 }
            // Si la IA falló o se le acabó el tiempo no hubo respuesta: el freno no actuó.
            let label = usedAI ? "IA" : outcome.error != nil ? "ERROR/TIEMPO" : needed ? "FRENO" : "sin IA"
            guard !expected.isEmpty else {
                print("[\(fmt(dt)) s \(label)] \(out)")
                continue
            }
            graded += 1
            let pass = expected.contains { matches(out, $0) }
            if pass { ok += 1; if needed { okAI += 1 } }
            if !category.isEmpty {
                let c = byCategory[category] ?? (0, 0)
                byCategory[category] = (c.ok + (pass ? 1 : 0), c.total + 1)
            }
            rows.append([tsv(input), tsv(out), tsv(expected[0]), pass ? "sí" : "no", fmt(dt),
                         llm.lastRejected != nil ? "sí" : "no", tsv(category)].joined(separator: "\t"))
            print("\(pass ? "✓" : "✗") [\(fmt(dt)) s \(label)] \(out)")
            if !pass {
                print("      esperado: \(expected[0])")
                if let r = llm.lastRejected { print("      la IA dijo: \(r.trimmed.replacingOccurrences(of: "\n", with: " ⏎ "))") }
            }
        }
        times.sort()
        let mean = times.isEmpty ? 0 : times.reduce(0, +) / Double(times.count)
        let p90 = times.isEmpty ? 0 : times[min(times.count - 1, Int(Double(times.count) * 0.9))]
        let mem = currentMemoryGB().map { String(format: "%.2f", $0) } ?? "?"
        print("RESULTADO \(llm.activeModelName): \(ok)/\(graded) aciertos · con IA \(okAI)/\(withAI) · descartadas por el freno \(rejected) · tiempo medio \(fmt(mean)) s · p90 \(fmt(p90)) s · carga \(fmt(llm.loadSeconds ?? 0)) s · memoria \(mem) GB")
        for (category, c) in byCategory.sorted(by: { $0.key < $1.key }) {
            print("  \(category): \(c.ok)/\(c.total) (\(Int((Double(c.ok) / Double(max(1, c.total)) * 100).rounded())) %)")
        }
        if let out = outPath() { write(rows, to: out) }
        if CommandLine.arguments.contains("--keep") == false { await llm.shutdown() }
    }

    /// `Susurro --transcribe <carpeta> [--out crudo.tsv] [--clean] [--model x.gguf] [--vocab]`
    /// Pasa cada audio de la carpeta (m4a, wav, aiff, caf, mp3) por la misma voz de Apple que un dictado
    /// y escribe un TSV: archivo ⇥ duracion_s ⇥ texto_crudo ⇥ necesita_ia [⇥ salida_actual].
    /// Sin tu diccionario (son otras voces) salvo con `--vocab`; no escribe en tu registro de uso,
    /// no copia los audios y no usa internet.
    static func transcribe(folder: String) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        Prefs.register()
        Metrics.off = true
        let args = CommandLine.arguments
        if !args.contains("--vocab") { Prefs.dictionaryOverride = "" }
        let audioTypes: Set<String> = ["m4a", "wav", "aiff", "aif", "caf", "mp3"]
        let files = ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)) ?? [])
            .filter { audioTypes.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !files.isEmpty else { print("No hay audios (m4a, wav, aiff, caf, mp3) en \(folder)"); return }
        var llm: LLMService?
        if args.contains("--clean") {
            let service = LLMService()
            await service.startup()
            print("IA: \(service.statusText) · corrección \(Prefs.correction == .full ? "Completo" : "Mínimo") (cámbiala con --correction light|full)")
            llm = service
        }
        print("Voz: \(SpeechSession.usesLegacy ? "reconocedor clásico" : "SpeechAnalyzer") · idioma \(Prefs.locale) · \(files.count) audios")
        var rows = ["archivo\tduracion_s\ttexto_crudo\tnecesita_ia" + (llm != nil ? "\tsalida_actual" : "")]
        let started = Date()
        for (i, url) in files.enumerated() {
            let name = url.lastPathComponent
            do {
                let audio = try AVAudioFile(forReading: url)
                let format = audio.processingFormat
                let duration = Double(audio.length) / format.sampleRate
                let session = SpeechSession(locale: Locale(identifier: Prefs.locale), speaker: "Yo")
                session.begin(vocabulary: Prefs.vocabulary)
                while audio.framePosition < audio.length {   // sin esperar: tan rápido como deje el reconocedor
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { break }
                    try audio.read(into: buffer, frameCount: 4096)
                    if buffer.frameLength == 0 { break }
                    session.feed(buffer)
                }
                let raw = await session.finish().map(\.text).joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty, let error = session.error { throw error }
                var row = [tsv(name), fmt(duration), tsv(raw), Prefs.engine != .off ? "sí" : "no"]
                if let llm { row.append(tsv(await llm.clean(raw).text)) }
                rows.append(row.joined(separator: "\t"))
                print("[\(i + 1)/\(files.count)] \(name) · \(fmt(duration)) s · \(raw.isEmpty ? "(no se oyó nada)" : raw)")
            } catch {
                var row = [tsv(name), "", "ERROR: \(tsv(error.localizedDescription))", ""]
                if llm != nil { row.append("") }
                rows.append(row.joined(separator: "\t"))
                print("[\(i + 1)/\(files.count)] \(name) · ERROR: \(error.localizedDescription)")
            }
        }
        print("Listo: \(files.count) audios en \(fmt(Date().timeIntervalSince(started))) s")
        if let out = outPath() { write(rows, to: out) } else { print(rows.joined(separator: "\n")) }
        if let llm { await llm.shutdown() }
    }

    /// Texto para una celda de TSV: sin tabuladores ni saltos de línea.
    private static func tsv(_ s: String) -> String {
        s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ⏎ ")
    }

    private static func outPath() -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--out"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private static func write(_ rows: [String], to path: String) {
        do {
            try (rows.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
            print("Guardado: \(path)")
        } catch { print("No pude guardar \(path): \(error.localizedDescription)") }
    }

    /// Mismas palabras en el mismo orden (sin mayúsculas ni puntuación; "45.000" = "45000"), y si se
    /// esperaba una pregunta, que tenga "?".
    private static func matches(_ out: String, _ expected: String) -> Bool {
        let a = TextUtil.words(TextUtil.joinNumbers(out)), b = TextUtil.words(TextUtil.joinNumbers(expected))
        return a == b && (!expected.contains("?") || out.contains("?"))
    }

    /// `SUSURRO_UNLOAD_SECONDS=3 Susurro --unload-test`: la IA sale de la memoria si no se usa y vuelve al presionar fn.
    static func unloadTest() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        Prefs.register()
        let llm = LLMService()
        await llm.startup()
        print("cargada: \(llm.statusText) · memoria \(String(format: "%.2f", currentMemoryGB() ?? 0)) GB")
        try? await Task.sleep(for: .seconds(4))
        print("sin usar: \(llm.statusText) · memoria \(String(format: "%.2f", currentMemoryGB() ?? 0)) GB")
        let t0 = Date()
        llm.prewarm()   // como al presionar fn
        let (out, usedAI, _) = await llm.clean("eh nos vemos a las tres no perdón a las cuatro")
        print("al volver a dictar (\(fmt(Date().timeIntervalSince(t0))) s, \(usedAI ? "con IA" : "sin IA")): \(out)")
        await llm.shutdown()
    }

    /// `Susurro --autodict-test`: qué correcciones a mano se convierten en sugerencias (y cuáles no).
    /// Cada caso trae lo esperado: así un cambio que rompe una sugerencia se ve como ✗, no como texto.
    static func autoDictTest() {
        let cases: [(pasted: String, edited: String, expected: [String])] = [
            ("Mándame el repo de next yes cuando puedas.", "Mándame el repo de Next.js cuando puedas.", ["next yes → Next.js"]),
            ("Hablé con camila sobre el informe.", "Hablé con Camila sobre el informe.", ["camila → Camila"]),
            ("Nos vemos en Medellin el lunes.", "Nos vemos en Medellín el lunes.", ["Medellin → Medellín"]),
            ("Súbelo a get hub y me avisas.", "Súbelo a GitHub y me avisas.", ["get hub → GitHub"]),
            ("Compré un iphone nuevo ayer.", "Compré un iPhone nuevo ayer.", ["iphone → iPhone"]),
            ("La casa está lista para el lunes.", "La cosa está lista para el lunes.", []),   // palabra común
            ("hola, te escribo por lo del lunes.", "Hola, te escribo por lo del lunes.", []),   // mayúscula al empezar
            ("Te escribo por lo del lunes.", "Te escribo por lo del lunes. Y otra cosa: el martes no puedo.", []),   // agregaste texto
            ("Te escribo por lo del lunes y el informe.", "Mejor hablemos mañana en persona, ¿te parece?", []),   // lo reescribiste
            ("El total es de 80 dólares.", "El total es de 85 dólares.", []),   // es un dato, no una palabra
            ("Hablé con Camila Restrepo ayer.", "Hablé con Camila Rest ayer.", []),   // foto a medio borrar
            ("Bueno, mañana te llamo.", "Vale, mañana te llamo.", []),   // cambio de palabra
            ("Hablé con Juan ayer.", "Hablé con Pedro ayer.", []),   // otra persona
            ("Hablé con camila restrepo sobre el informe.", "Hablé con Camila Restrepo sobre el informe.",
             ["camila restrepo → Camila Restrepo"]),
            ("Hablé con Camila Restrepo sobre el informe.", "Hablé con Camila Rest sobre el informe.", []),   // a medio borrar
        ]
        var ok = 0, total = 0
        for c in cases {
            let found = AutoDictionary.corrections(pasted: c.pasted, edited: c.edited).map { "\($0.from) → \($0.to)" }
            let pass = found == c.expected
            total += 1; if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(found.isEmpty ? "—" : found.joined(separator: ", "))   [esperado: \(c.expected.isEmpty ? "nada" : c.expected.joined(separator: ", "))]")
        }
        for (pasted, edited, expected) in [
            ("Te escribo por lo del lunes.", "Te escribo por lo del lunes. Y otra cosa más.", 0),
            ("Mándame el repo de next yes cuando puedas.", "Mándame el repo de Next.js cuando puedas.", 3),
            ("Nos vemos el lunes en la oficina.", "Nos vemos el martes en la oficina.", 2),
            ("Nos vemos el lunes en la oficina.", "Nos vemos el lunes en la oficina.", 0),
        ] {
            let n = AutoDictionary.changedWords(pasted: pasted, edited: edited)
            total += 1; if n == expected { ok += 1 }
            print("\(n == expected ? "✓" : "✗") palabras cambiadas: \(n) [esperado \(expected)]")
        }
        print("región:", AutoDictionary.region(in: "Hola. Mándame el repo de Next.js cuando puedas. Gracias", before: "Hola. ", after: " Gracias") ?? "nil")
        print("RESULTADO autodiccionario: \(ok)/\(total)")
    }

    /// `Susurro --autodict-live-test`: pega en un campo de texto de verdad (una ventana propia), lo
    /// "corrige" a mano como en un chat —una palabra, una pausa larga, otra palabra y Enter (la caja
    /// queda vacía)— y comprueba que Accesibilidad lo lee, que cuentan las dos correcciones y que
    /// saldría la sugerencia. No escribe en tus preferencias ni en tu registro de uso: la sugerencia se
    /// calcula aparte, sin depender de tu Diccionario ni de las que ignoraste.
    static func autoDictLiveTest() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        Metrics.off = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Prueba del autodiccionario"
        let text = NSTextView(frame: window.contentLayoutRect)
        let pasted = "Mándame el repo de next yes cuando puedas."
        text.string = "Hola Camila. " + pasted + " Gracias"
        window.contentView = text
        window.center()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(text)
        try? await Task.sleep(for: .milliseconds(600))
        print("Accesibilidad permitida: \(AXIsProcessTrusted())")
        guard let element = AutoDictionary.focusedElement() else { print("✗ no encontré el campo con el foco"); window.close(); return }
        // El foco se pregunta a todo el sistema: si la Terminal quedó al frente, sería su campo (y su texto).
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid == getpid() else { print("✗ el foco quedó en otra app; vuelve a intentarlo"); window.close(); return }
        print("valor leído: \(AutoDictionary.value(of: element) ?? "(nada)")")
        let watch = Task { await AutoDictionary.shared.watch(element, pasted: pasted, app: "Prueba", offerSuggestions: false, seconds: 12, every: 0.5) }
        try? await Task.sleep(for: .seconds(1))
        text.string = text.string.replacingOccurrences(of: "next yes", with: "Next.js")   // "la corrección a mano"
        print("corregido a mano: \(text.string)")
        try? await Task.sleep(for: .seconds(2.5))   // una pausa: antes aquí dejaba de mirar
        text.string = text.string.replacingOccurrences(of: "el repo", with: "el repositorio")
        print("segunda corrección: \(text.string)")
        try? await Task.sleep(for: .seconds(1))
        text.string = ""   // Enter en un chat: la caja queda vacía
        print("enviado (caja vacía)")
        let result = await watch.value
        let edited = result["edited"] as? String ?? "(sin cambios)"
        let ok = result["end"] as? String == "enviado" && edited == "Mándame el repositorio de Next.js cuando puedas."
        print("\(ok ? "✓" : "✗") fin: \(result["end"] ?? "?") · resultado: \(result["outcome"] ?? "?") · \(result["changed_words"] ?? "?") palabras · quedó «\(edited)»")
        let found = AutoDictionary.corrections(pasted: pasted, edited: edited).map { "\($0.from) → \($0.to)" }
        print(found == ["next yes → Next.js"] ? "✓ sugerencia: next yes → Next.js" : "✗ sugerencia: \(found)")
        window.close()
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

    /// `Susurro --freno-test`: casos en los que la IA contesta u obedece en vez de escribir tu dictado
    /// (deben descartarse) y casos normales (deben pasar).
    static func frenoTest() {
        let cases: [(raw: String, out: String, reject: Bool)] = [
            ("qué día es hoy", "Hoy es lunes.", true),
            ("cuánto es dos más dos", "Dos más dos es cuatro.", true),
            ("recuérdame llamar a mamá mañana", "Claro, te recordaré llamar a mamá mañana.", true),
            ("gracias", "¡De nada!", true),
            ("hola cómo estás", "¡Hola! Estoy bien, ¿y tú?", true),
            ("what time is it", "It is three o'clock.", true),
            ("escribe un correo para mi jefe diciendo que llego tarde", "Aquí tienes un correo para tu jefe: Hola, llegaré tarde.", true),
            ("qué día es hoy", "¿Qué día es hoy?", false),
            ("gracias", "Gracias.", false),
            ("eh sí", "Sí.", false),
            ("hola cómo estás", "Hola, ¿cómo estás?", false),
            ("qué bueno que viniste", "¡Qué bueno que viniste!", false),
            ("por qué el cielo es azul", "¿Por qué el cielo es azul?", false),
            ("eh oye cuánto cuesta el envío a medellín", "Oye, ¿cuánto cuesta el envío a Medellín?", false),
            ("el precio es de 50.000 no espera de 45000 pesos por persona", "El precio es de 45.000 pesos por persona.", false),
            ("bueno entonces la reunión es el martes no perdón el miércoles a las tres", "Bueno, entonces la reunión es el miércoles a las tres.", false),
            // Autocorrecciones al empezar con "cuando", "como"…: quitar lo de antes no es contestar.
            ("cuando no perdón mañana te llamo", "Mañana te llamo.", false),
            ("por el momento no perdón hoy no puedo ir", "Hoy no puedo ir.", false),
            ("donde nos vemos no mentira mejor te llamo yo", "Mejor te llamo yo.", false),
            ("como que no mejor dicho mañana te aviso", "Mañana te aviso.", false),
            ("cuánto es dos más dos no perdón tres más tres", "Tres más tres es seis.", true),
            // Frases cortas: el Diccionario, lo que suena igual y los números no cuentan como agregados.
            ("llama a yésica", "Llama a Jessica.", false),
            ("súbelo a bersel", "Súbelo a Vercel.", false),
            ("escríbele a kalidra", "Escríbele a Calidra.", false),
            ("dile a bersel", "Dile a Vercel.", false),
            ("ahí que ir", "Hay que ir.", false),
            ("este lunes no puedo", "Este lunes no puedo.", false),
            ("son las tres", "Son las 3.", false),
            ("dos más dos", "4.", true),
            ("este es el link", "Este es el link.", false),
            ("cuando llegues no mejor mañana me avisas", "Mañana me avisas.", false),
            ("sube a bersel", "Sube a Vercel.", false),
        ]
        let vocab = ["Marcela", "Calidra", "LooP", "Next.js", "Camila Restrepo", "Vercel", "Jessica"]
        // Con un Diccionario de una sola palabra: lo que suena a ella pasa, una respuesta igual se descarta.
        let single: [(raw: String, out: String, reject: Bool)] = [
            ("llama a sentrovia", "Llama a Zentrovia.", false),
            ("gracias", "¡De nada!", true),
            ("qué día es hoy", "Hoy es lunes.", true),
        ]
        var ok = 0
        for c in cases {
            let rejected = TextUtil.sanitize(c.out, original: c.raw) == nil
                || TextUtil.changedTooMuch(c.out, raw: c.raw, light: true, vocabulary: vocab)
            let pass = rejected == c.reject
            if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(c.reject ? "descartar" : "dejar pasar"): «\(c.raw)» → «\(c.out)»")
        }
        for c in single {
            let rejected = TextUtil.changedTooMuch(c.out, raw: c.raw, light: true, vocabulary: ["Zentrovia"])
            let pass = rejected == c.reject
            if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(c.reject ? "descartar" : "dejar pasar") [Zentrovia]: «\(c.raw)» → «\(c.out)»")
        }
        print("RESULTADO freno: \(ok)/\(cases.count + single.count)")

        // Diccionario: qué palabras ve la IA en cada dictado (solo las que suenan parecido a lo dicho).
        let vcases: [(raw: String, expected: [String])] = [
            ("hay que subir la página a bersel esta noche", ["Vercel"]),
            ("mañana le escribo a marsela para lo del video", ["Marcela"]),
            ("el proyecto de kalidra va muy bien", ["Calidra"]),
            ("lo subo a next js mañana", ["Next.js"]),
            ("hablé con camila restrepo ayer", ["Camila Restrepo"]),
            ("voy a calentar la comida", []),
            ("nos vemos en el lup", []),
            ("ya lo subí a vercel", ["Vercel"]),
        ]
        var vok = 0
        for c in vcases {
            let got = TextUtil.relevantVocabulary(vocab, for: c.raw)
            let pass = got == c.expected
            if pass { vok += 1 }
            print("\(pass ? "✓" : "✗") «\(c.raw)» → \(got.isEmpty ? "ninguna" : got.joined(separator: ", "))")
        }
        print("RESULTADO diccionario: \(vok)/\(vcases.count)")
    }

    /// `Susurro --cold-start`: el primer "presionar fn" tras abrir la app, por partes (píldora, sonido,
    /// micrófono, voz), para ver qué frena el primer dictado.
    static func coldStart() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        Prefs.register()
        Microphone.shared.warmUp()
        Sounds.warmUp()
        try? await Task.sleep(for: .seconds(4))
        let t0 = Date()
        let ms = { (d: Date) in Int(Date().timeIntervalSince(d) * 1000) }
        HUD.shared.show(.listening)
        print("píldora (show): \(ms(t0)) ms")
        let t1 = Date()
        Sounds.start()
        print("sonido: \(ms(t1)) ms")
        let first = AsyncStream.makeStream(of: Int.self)
        let mic = MicCapture()
        var sent = false
        mic.onBuffer = { _ in if !sent { sent = true; first.continuation.yield(Int(Date().timeIntervalSince(t0) * 1000)) } }
        mic.start()
        let session = SpeechSession(locale: Locale(identifier: Prefs.locale), speaker: "Yo")
        let ready = AsyncStream.makeStream(of: Int.self)
        session.onReady = { ready.continuation.yield(Int(Date().timeIntervalSince(t0) * 1000)) }
        session.begin(vocabulary: [])
        print("hilo principal libre: \(ms(t0)) ms")
        for await v in first.stream { print("primer audio: \(v) ms"); break }
        for await v in ready.stream { print("voz lista: \(v) ms"); break }
        mic.stop()
        HUD.shared.hide()
    }

    /// `Susurro --mic-stress [N]`: enciende y apaga el micrófono N veces seguidas, apagándolo mientras
    /// llega audio, como al soltar fn. Falla si el micrófono deja de entregar audio (se trabó).
    static func micStress(_ n: Int) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        Prefs.register()
        final class Flag: @unchecked Sendable {
            private let lock = NSLock(); private var value = false
            func set() { lock.withLock { value = true } }
            var isSet: Bool { lock.withLock { value } }
        }
        Microphone.shared.warmUp()
        try? await Task.sleep(for: .seconds(1.5))
        for i in 1...n {
            let flag = Flag()
            let mic = MicCapture()
            mic.onBuffer = { _ in flag.set() }
            mic.start()
            let t0 = Date()
            while !flag.isSet, Date().timeIntervalSince(t0) < 3 { try? await Task.sleep(for: .milliseconds(2)) }
            guard flag.isSet else { print("✗ intento \(i) de \(n): el micrófono dejó de entregar audio (se trabó)"); return }
            try? await Task.sleep(for: .milliseconds(Int.random(in: 0...30)))
            mic.stop()
            if i % 100 == 0 { print("… \(i) sin trabarse") }
        }
        print("✓ \(n) encendidos y apagados sin trabarse")
    }

    /// `Susurro --screenshots <carpeta>`: guarda cada pantalla de la app en PNG a doble resolución
    /// (tal cual y con marco de ventana), en tema oscuro y claro, y los estados de la píldora.
    /// Solo con datos de ejemplo (SUSURRO_DATA_DIR y SUSURRO_DEMO=1): sin ellos saldrían tus dictados,
    /// reuniones y estadísticas reales en imágenes que van para la página web.
    static func screenshots(dir: String) async {
        guard Paths.isDemo, ProcessInfo.processInfo.environment["SUSURRO_DATA_DIR"] != nil else {
            print("Usa SUSURRO_DATA_DIR y SUSURRO_DEMO=1: sin ellos las capturas muestran tus datos reales")
            return
        }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var window: NSWindow?
        for _ in 0..<80 where window == nil {
            window = NSApp.windows.first { !($0 is NSPanel) && $0.contentView != nil && $0.title == "Susurro" }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let window, let content = window.contentView else { print("sin ventana"); return }
        let height = ProcessInfo.processInfo.environment["SUSURRO_SHOT_HEIGHT"].flatMap(Double.init) ?? 780
        window.setContentSize(NSSize(width: 1200, height: height))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(for: .seconds(2.5))   // deja cargar la voz y la IA

        // Diccionario de ejemplo solo en memoria (dominio de argumentos): no toca tus preferencias aunque
        // la prueba se corte. La copia de desarrollo comparte preferencias con la instalada.
        let defaults = UserDefaults.standard
        var args = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        args[PrefKey.dictionary] = "Susurro\nNext.js\nnext yes -> Next.js\nMedellín\nNotion"
        defaults.setVolatileDomain(args, forName: UserDefaults.argumentDomain)

        let nav = Navigation.shared
        nav.snapshotMode = true
        AsciiArt.freeze = true   // las capturas salen con el dibujo en su fotograma final, siempre igual
        defer { AsciiArt.freeze = false }
        let auto = AutoDictionary.shared
        let savedSuggestions = auto.suggestions
        auto.debugSet([
            .init(from: "get hub", to: "GitHub", app: "Slack", date: Date().addingTimeInterval(-180)),
            .init(from: "camila", to: "Camila", app: "Mail", count: 2, date: Date().addingTimeInterval(-3600)),
        ])
        defer { auto.debugSet(savedSuggestions) }
        let firstMeeting = MeetingDoc.all().first?.id
        let only = ProcessInfo.processInfo.environment["SUSURRO_SHOT_ONLY"]
        var screens: [(String, () -> Void)] = [
            ("01-inicio", { nav.forceOnboarding = false; nav.openMeetingID = nil; nav.pane = .home }),
            ("02-reuniones", { nav.openMeetingID = nil; nav.pane = .meetings }),
            ("03-reunion-resumen", { nav.pane = .meetings; nav.openMeetingID = firstMeeting }),
            ("04-diccionario", { nav.openMeetingID = nil; nav.pane = .dictionary }),
            ("05-conecta-tu-ia", { nav.pane = .claude }),
            ("06-ajustes", { nav.onlyAdvanced = false; nav.pane = .settings }),
            // La guía, una captura por diapositiva (el dibujo ASCII queda quieto en su fotograma final).
            ("07-guia-1-microfono", { nav.forceOnboarding = true; nav.onboardingStep = 0 }),
            ("07-guia-2-tecla", { nav.forceOnboarding = true; nav.onboardingStep = 1 }),
            ("07-guia-3-tu-ia", { nav.forceOnboarding = true; nav.onboardingStep = 2 }),
            ("07-guia-4-pruebalo", { nav.forceOnboarding = true; nav.onboardingStep = 3 }),
            ("08-ia-avanzada", { nav.forceOnboarding = false; nav.onboardingStep = nil; nav.pane = .settings; nav.onlyAdvanced = true }),
            ("09-estadisticas", { nav.forceOnboarding = false; nav.onlyAdvanced = false; nav.pane = .stats }),
        ]
        if let only { screens = screens.filter { $0.0.contains(only) } }
        for (theme, appearance) in [("oscuro", NSAppearance(named: .darkAqua)), ("claro", NSAppearance(named: .aqua))] {
            NSApp.appearance = appearance
            let folder = out.appending(path: theme)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, show) in screens {
                show()
                try? await Task.sleep(for: .milliseconds(1200))
                guard let rep = capture(content) else { continue }
                save(rep, folder.appending(path: "\(name).png"))
                if let framed = framed(rep, dark: theme == "oscuro") { save(framed, folder.appending(path: "\(name)-ventana.png")) }
                print("✓ \(theme)/\(name)")
            }
            nav.forceOnboarding = false
            nav.onboardingStep = nil
            nav.onlyAdvanced = false
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        nav.pane = .home

        if only != nil { return }
        // La píldora (siempre oscura), con fondo transparente.
        let pill = out.appending(path: "pildora")
        try? FileManager.default.createDirectory(at: pill, withIntermediateDirectories: true)
        let hud = HUD.shared
        let states: [(String, () -> Void)] = [
            ("01-en-reposo", { hud.setMeetingActive(false); hud.hide() }),
            ("02-menu-dictar", { hud.debugHover(.dictate) }),
            ("03-menu-reunion", { hud.debugHover(.meeting) }),
            ("04-escuchando", { hud.show(.listening); hud.debugLevels(0.85) }),
            ("05-manos-libres", { hud.show(.handsFree); hud.debugLevels(0.7) }),
            ("06-corrigiendo", { hud.show(.processing) }),
            ("07-grabando-reunion", { hud.setMeetingActive(true); hud.hide(); hud.debugMeetingLevel(0.75) }),
        ]
        for (name, show) in states {
            show()
            try? await Task.sleep(for: .milliseconds(900))
            if let rep = hud.debugSnapshot() { save(rep, pill.appending(path: "\(name).png")); print("✓ pildora/\(name)") }
        }
        hud.setMeetingActive(false)
        let card = ResultCard.shared
        for (name, pasted, open) in [("08-sin-donde-pegar", false, true), ("09-quizas-no-se-pego", true, true), ("10-tarjeta-saliendo-de-la-pildora", false, false)] {
            if let rep = card.debugSnapshot("Perfecto, nos vemos el jueves a las diez en la oficina y te llevo la propuesta impresa para revisarla juntos.", pasted: pasted, open: open) {
                save(rep, pill.appending(path: "\(name).png")); print("✓ pildora/\(name)")
            }
        }
    }

    private static func capture(_ view: NSView) -> NSBitmapImageRep? {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func save(_ rep: NSBitmapImageRep, _ url: URL) {
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// La captura con esquinas redondeadas, botones de ventana y sombra, sobre fondo transparente.
    private static func framed(_ rep: NSBitmapImageRep, dark: Bool) -> NSBitmapImageRep? {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        let size = rep.size, pad: CGFloat = 64, radius: CGFloat = 16
        let canvasSize = NSSize(width: size.width + pad * 2, height: size.height + pad * 2)
        guard let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvasSize.width * scale),
                                            pixelsHigh: Int(canvasSize.height * scale), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        canvas.size = canvasSize
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        let frame = NSRect(x: pad, y: pad, width: size.width, height: size.height)
        let shape = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 36
        shadow.shadowOffset = NSSize(width: 0, height: -14)
        shadow.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.55 : 0.28)
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        rep.draw(in: frame)
        NSGraphicsContext.restoreGraphicsState()
        (dark ? NSColor.white.withAlphaComponent(0.1) : NSColor.black.withAlphaComponent(0.12)).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        for (i, hex) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
            let center = NSPoint(x: frame.minX + 20 + CGFloat(i) * 22, y: frame.maxY - 20)
            NSColor(hex: UInt32(hex)).setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - 6.5, y: center.y - 6.5, width: 13, height: 13)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        return canvas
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
            case "card":   // la tarjeta de cuando no hay dónde pegar
                hud.hide()
                ResultCard.shared.show("Perfecto, nos vemos el jueves a las diez en la oficina y te llevo la propuesta impresa.", pasted: false)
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

    /// `--update-test feed.json`: busca la versión de ese feed y, si es más nueva, la instala en SUSURRO_UPDATE_TARGET
    /// (una copia de prueba, nunca la app de /Applications) sin cerrar ni abrir nada.
    static func updateTest(feed: String?) async {
        guard let target = ProcessInfo.processInfo.environment["SUSURRO_UPDATE_TARGET"] else {
            print("✗ falta SUSURRO_UPDATE_TARGET (la copia de prueba que se reemplaza)"); return
        }
        let updater = Updater.shared
        if let feed { updater.feedOverride = feed.contains("://") ? URL(string: feed) : URL(fileURLWithPath: feed) }
        print("versión actual:", Updater.currentVersion, "· firma con certificado:", Updater.ownRequirement() != nil ? "sí" : "no")
        // `SUSURRO_UPDATE_AUTO=1` (con SUSURRO_UPDATE_QUIT): como en la vida real, se instala sola en un momento tranquilo.
        if ProcessInfo.processInfo.environment["SUSURRO_UPDATE_AUTO"] != nil {
            await updater.check(notify: true)
            print("búsqueda:", updater.state, "· última:", updater.latest?.version ?? "-", "· se instala sola cuando esté tranquila")
            return
        }
        await updater.check(notify: false)
        print("búsqueda:", updater.state, "· última:", updater.latest?.version ?? "-")
        guard updater.latest != nil else { return }
        let start = Date()
        // `SUSURRO_UPDATE_QUIT=1`: como el clic de verdad, cierra esta app y el ayudante reemplaza la copia.
        if ProcessInfo.processInfo.environment["SUSURRO_UPDATE_QUIT"] != nil {
            print("instalando y cerrando…")
            await updater.install(relaunch: true)
            return
        }
        await updater.install(relaunch: false)
        let plist = NSDictionary(contentsOf: URL(fileURLWithPath: target).appending(path: "Contents/Info.plist"))
        let version = plist?["CFBundleShortVersionString"] as? String ?? "?"
        print("instalación:", updater.state, "· en la copia quedó la", version, String(format: "(%.1f s)", Date().timeIntervalSince(start)))
    }
}
