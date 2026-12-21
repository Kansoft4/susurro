import Foundation

/// Registro de uso para pruebas (opcional, solo en tu Mac). Cada dictado, reunión, cambio de modelo y
/// muestra de memoria/CPU queda como una línea JSON en ~/Library/Application Support/Susurro/Metricas,
/// un archivo por día. `Metrics.report(days:)` lo resume en Markdown (Ajustes, `--report` y la
/// herramienta usage_report de Claude).
enum Metrics {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: PrefKey.collectMetrics) }
    static var folder: URL { Paths.support.appending(path: "Metricas") }
    private static let queue = DispatchQueue(label: "susurro.metrics", qos: .utility)

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Antes de salir (⌘Q o fin de una prueba), termina de escribir lo pendiente.
    private static let flushAtExit: Void = { atexit { Metrics.flush() } }()
    static func flush() { queue.sync {} }

    /// Ninguna prueba por línea de comandos (--algo) escribe en tu registro: la app normal se abre sin
    /// argumentos; --mcp y --report solo leen. La copia de desarrollo comparte preferencias y carpeta
    /// con la instalada, así que sin esto las pruebas se mezclaban con tu uso real.
    nonisolated(unsafe) static var off = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }

    static func log(_ event: String, _ fields: [String: Any] = [:]) {
        guard enabled, !off else { return }
        _ = flushAtExit
        var object = fields.compactMapValues(clean)
        object["e"] = event
        let now = Date()
        object["t"] = now.timeIntervalSince1970
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        let url = folder.appending(path: "\(dayFormat.string(from: now)).jsonl")
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // O_APPEND: cada línea va entera al final aunque otro proceso (otra copia de Susurro) escriba
            // el mismo archivo; con seekToEnd + write podían pisarse.
            let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
            guard fd >= 0 else { return }
            defer { close(fd) }
            let line = data + Data("\n".utf8)
            _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        }
    }

    /// Borra todo el registro (y los resúmenes guardados). En la cola, para no cruzarse con una escritura.
    static func erase() {
        queue.sync { try? FileManager.default.removeItem(at: folder) }
    }

    /// JSON no acepta NaN ni infinitos; los decimales se redondean.
    private static func clean(_ value: Any) -> Any? {
        switch value {
        case let d as Double: return d.isFinite ? NSDecimalNumber(string: String(format: "%.3f", d)) : nil
        case let s as String: return s
        case let b as Bool: return b
        case let i as Int: return i
        case let a as [Any]: return a.compactMap(clean)
        case let o as [String: Any]: return o.compactMapValues(clean)
        default: return "\(value)"
        }
    }

    // MARK: - Memoria y CPU cada 10 minutos

    private static var lastCPU: (cpu: Double, wall: Date)?

    /// Segundos de CPU que lleva usados este proceso.
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return s(usage.ru_utime) + s(usage.ru_stime)
    }

    /// Memoria que macOS ya pasó al disco, en GB. Si es mucha, el Mac está corto de memoria y todo
    /// (también Susurro al presionar fn) tarda más en despertar.
    static func swapUsedGB() -> Double? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return Double(usage.xsu_used) / 1_073_741_824
    }

    static func sampleResources(extra: [String: Any]) {
        guard enabled else { return }
        let cpu = cpuSeconds(), now = Date()
        var fields = extra
        fields["memory_gb"] = currentMemoryGB() ?? 0
        if let swap = swapUsedGB() { fields["swap_gb"] = swap }
        if let last = lastCPU, now.timeIntervalSince(last.wall) > 1 {
            fields["cpu_pct"] = (cpu - last.cpu) / now.timeIntervalSince(last.wall) * 100
        }
        lastCPU = (cpu, now)
        log("resources", fields)
    }

    // MARK: - Leer y resumir

    /// Los archivos .jsonl del registro (uno por día), del más viejo al más nuevo.
    private static func dayFiles() -> [(url: URL, day: Date)] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }
            .compactMap { url in dayFormat.date(from: url.deletingPathExtension().lastPathComponent).map { (url, $0) } }
            .sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }

    static func events(days: Int) -> [[String: Any]] {
        // Por calendario y no por 86.400 s: con el cambio de hora un día dura 23 o 25 horas.
        let today = Calendar.current.startOfDay(for: Date())
        let since = Calendar.current.date(byAdding: .day, value: -(max(1, days) - 1), to: today) ?? .distantPast
        var out: [[String: Any]] = []
        for (file, day) in dayFiles() where day >= since {
            // Una línea con un carácter cortado (dos escrituras cruzadas) se salta sola; no se pierde el día.
            let text = String(decoding: (try? Data(contentsOf: file)) ?? Data(), as: UTF8.self)
            for line in text.split(separator: "\n") {
                if let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] { out.append(o) }
            }
        }
        return out
    }

    /// Cuántos dictados hay registrados y desde cuándo (para Ajustes). Se cuenta sobre los bytes, sin
    /// decodificar cada línea: con meses de registro, leerlo todo tardaba más de un segundo.
    static func status() -> (dictations: Int, since: Date?) {
        let files = dayFiles()
        // Con .sortedKeys siempre se escribe igual; la comilla final deja fuera dictation_empty y
        // dictation_cancelled, y dentro de un texto las comillas van escapadas (\"), así que no coincide.
        let needle = Data("\"e\":\"dictation\"".utf8)
        var count = 0
        for (file, _) in files {
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
            var from = data.startIndex
            while from < data.endIndex, let r = data.range(of: needle, in: from..<data.endIndex) {
                count += 1
                from = r.upperBound
            }
        }
        return (count, files.first?.day)
    }

    static func report(days: Int = 7, examples: Bool = true) -> String {
        // Apagado, no se entrega nada (tampoco a tu IA por usage_report), aunque queden archivos viejos.
        guard enabled else { return "El registro de uso está apagado (Ajustes › Tus datos › Registro de uso para pruebas)." }
        let all = events(days: days)
        guard !all.isEmpty else {
            return "No hay datos de los últimos \(days) \(days == 1 ? "día" : "días"). Dicta un rato y vuelve a mirar."
        }
        func of(_ e: String) -> [[String: Any]] { all.filter { $0["e"] as? String == e } }
        func d(_ o: [String: Any], _ k: String) -> Double? { (o[k] as? Double) ?? (o[k] as? Int).map(Double.init) }
        func b(_ o: [String: Any], _ k: String) -> Bool { o[k] as? Bool ?? false }
        func s(_ o: [String: Any], _ k: String) -> String? { o[k] as? String }
        func pct(_ a: Int, _ total: Int) -> String { total == 0 ? "—" : "\(Int((Double(a) / Double(total) * 100).rounded())) %" }
        func num(_ x: Double, _ digits: Int = 2) -> String { String(format: "%.\(digits)f", x).replacingOccurrences(of: ".", with: ",") }
        func stats(_ xs: [Double]) -> String {
            let v = xs.sorted()
            guard !v.isEmpty else { return "—" }
            return "mediana \(num(v[v.count / 2])) s · p90 \(num(v[min(v.count - 1, Int(Double(v.count) * 0.9))])) s"
        }
        func thousands(_ n: Int) -> String {
            let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "es")
            return f.string(from: NSNumber(value: n)) ?? "\(n)"
        }

        let times = all.compactMap { $0["t"] as? Double }.map { Date(timeIntervalSince1970: $0) }
        let df = DateFormatter(); df.locale = Locale(identifier: "es"); df.dateFormat = "d 'de' MMMM"
        let dictations = of("dictation")
        let activeDays = Set(dictations.compactMap { $0["t"] as? Double }.map { dayFormat.string(from: Date(timeIntervalSince1970: $0)) }).count

        var md = "# Susurro · cómo te fue\n\n"
        md += "Del \(df.string(from: times.min()!)) al \(df.string(from: times.max()!)) · \(activeDays) \(activeDays == 1 ? "día" : "días") con dictados · "
        md += "versión \(s(of("app_start").last ?? [:], "version") ?? "?")\n\n"

        // Dictado
        let words = dictations.compactMap { d($0, "words") }.reduce(0, +)
        let audio = dictations.compactMap { d($0, "audio_s") }.reduce(0, +)
        let saved = max(0, words / 40 - audio / 60)
        md += "## Dictado\n\n"
        md += "- **\(dictations.count) \(dictations.count == 1 ? "dictado" : "dictados")** · \(thousands(Int(words))) palabras · \(Int((audio / 60).rounded())) min dictando\n"
        md += "- Unos \(Int(saved.rounded())) min ahorrados frente a escribir\n"
        md += "- Desde que sueltas fn hasta el texto pegado: \(stats(dictations.compactMap { d($0, "total_s") }))\n"
        let withAI = dictations.filter { b($0, "ai_needed") }
        let noAI = dictations.filter { !b($0, "ai_needed") }
        // Desde que todo dictado pasa por la IA, ai_needed solo es falso si la IA estaba apagada.
        md += "  - Sin IA (estaba apagada): \(noAI.count) · \(stats(noAI.compactMap { d($0, "total_s") }))\n"
        md += "  - Con IA: \(withAI.count) · \(stats(withAI.compactMap { d($0, "total_s") }))\n"
        md += "- Voz a texto (tras soltar fn): \(stats(dictations.compactMap { d($0, "asr_s") }))\n"
        let starts = all.filter { ["dictation", "dictation_empty", "dictation_cancelled"].contains(s($0, "e") ?? "") && $0["mic_s"] != nil }
        if !starts.isEmpty {
            md += "- Al presionar fn (\(starts.count) \(starts.count == 1 ? "vez" : "veces")):\n"
            md += "  - Susurro lo detecta: \(stats(starts.compactMap { d($0, "key_lag_s") }))\n"
            md += "  - Sale la píldora: \(stats(starts.compactMap { d($0, "pill_s") }))\n"
            md += "  - Se abre el micrófono: \(stats(starts.compactMap { d($0, "mic_s") }))\n"
        }
        let edits = of("edit_check")
        let checked = edits.filter { s($0, "outcome") != "no se pudo leer" }
        // Antes de que existiera "end", enviar el mensaje (la caja queda vacía) se contaba como borrar todo.
        let corrected = checked.filter { s($0, "outcome") == "corregido" && !(s($0, "edited") ?? "x").trimmed.isEmpty }
        md += "- **Los corregiste a mano después de pegar: \(corrected.count) de \(checked.count) revisables (\(pct(corrected.count, checked.count)))**"
        md += edits.count > checked.count ? " · en \(edits.count - checked.count) no pude leer el campo (apps que no lo permiten)\n" : "\n"
        md += "- Cancelados: \(of("dictation_cancelled").count) · En silencio: \(of("dictation_empty").count)\n\n"

        // IA
        md += "## IA\n\n"
        if withAI.isEmpty {
            if !dictations.isEmpty { md += "- La IA no corrigió ningún dictado (estaba apagada).\n" }
        } else {
            md += "| Modelo | Dictados con IA | Aceptados | Descartados por el freno | Errores | Tiempo de la IA |\n|---|---|---|---|---|---|\n"
            let byModel = Dictionary(grouping: withAI) { s($0, "model") ?? "?" }
            for (model, list) in byModel.sorted(by: { $0.value.count > $1.value.count }) {
                let used = list.filter { b($0, "ai_used") }.count
                let rejected = list.filter { b($0, "ai_rejected") }.count
                let errors = list.filter { s($0, "ai_error") != nil }.count
                md += "| \(model) | \(list.count) | \(pct(used, list.count)) | \(rejected) | \(errors) | \(stats(list.compactMap { d($0, "ai_s") })) |\n"
            }
        }
        let loads = of("model_load")
        md += "\n- Cargas del modelo: \(loads.count) · \(stats(loads.compactMap { d($0, "seconds") }))\n"
        md += "- Pausas por inactividad para liberar memoria: \(of("model_unload").filter { s($0, "reason") == "inactividad" }.count)\n"
        let switches = of("engine").map { e -> String in
            s(e, "engine") == "local" ? (s(e, "model") ?? "?") : (s(e, "model") ?? s(e, "engine") ?? "?")
        }
        if !switches.isEmpty { md += "- Cambios de IA: \(switches.joined(separator: " → "))\n" }
        md += "\n"

        // Recursos
        let res = of("resources")
        if !res.isEmpty {
            let mem = res.compactMap { d($0, "memory_gb") }.sorted()
            let cpu = res.compactMap { d($0, "cpu_pct") }.sorted()
            md += "## Memoria y CPU (cada 10 min)\n\n"
            md += "- Memoria de Susurro: mediana \(num(mem[mem.count / 2])) GB · máx. \(num(mem.last ?? 0)) GB\n"
            if !cpu.isEmpty { md += "- CPU promedio por intervalo: mediana \(num(cpu[cpu.count / 2], 1)) % · máx. \(num(cpu.last ?? 0, 1)) %\n" }
            md += "\n"
        }

        // Reuniones
        let meetings = of("meeting")
        if !meetings.isEmpty {
            md += "## Reuniones\n\n- \(meetings.count) \(meetings.count == 1 ? "reunión" : "reuniones") · \(Int(meetings.compactMap { d($0, "minutes") }.reduce(0, +))) min\n"
            md += "- Tiempo del resumen: \(stats(meetings.compactMap { d($0, "summary_s") }))\n\n"
        }

        // Diccionario y apps
        let sugg = of("suggestion")
        md += "## Diccionario\n\n- Sugerencias: \(of("edit_check").compactMap { $0["suggested"] as? [Any] }.reduce(0) { $0 + $1.count }) ofrecidas · "
        md += "\(sugg.filter { s($0, "action") == "agregada" }.count) agregadas · \(sugg.filter { s($0, "action") == "ignorada" }.count) ignoradas\n\n"
        let apps = Dictionary(grouping: dictations) { s($0, "app") ?? "?" }.map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }
        md += "## Dónde dictas\n\n" + apps.prefix(8).map { "- \($0.0): \($0.1) (\(pct($0.1, dictations.count)))" }.joined(separator: "\n") + "\n\n"

        guard examples else { return md }
        md += "## Ejemplos para revisar\n\n"
        /// Una línea por caso distinto, con cuántas veces pasó.
        func counted(_ lines: [String]) -> [String] {
            var order: [String] = [], count: [String: Int] = [:]
            for l in lines { if count[l] == nil { order.append(l) }; count[l, default: 0] += 1 }
            return order.map { count[$0]! > 1 ? "\($0) (×\(count[$0]!))" : $0 }
        }
        let fixed = counted(corrected.compactMap { e -> String? in
            guard let pasted = s(e, "pasted"), let edited = s(e, "edited") else { return nil }
            return "- «\(pasted)» → «\(edited)»"
        })
        if !fixed.isEmpty { md += "**Lo que corregiste a mano** (texto pegado → lo que dejaste):\n\n" + fixed.suffix(15).joined(separator: "\n") + "\n\n" }
        let rejectedList = counted(dictations.filter { b($0, "ai_rejected") }.compactMap { e -> String? in
            guard let raw = s(e, "raw"), let ai = s(e, "ai_rejected_text") else { return nil }
            return "- Dijiste «\(raw)» · la IA propuso «\(ai)»"
        })
        if !rejectedList.isEmpty { md += "**Respuestas de la IA que el freno descartó:**\n\n" + rejectedList.suffix(10).joined(separator: "\n") + "\n\n" }
        let slow = dictations.sorted { (d($0, "total_s") ?? 0) > (d($1, "total_s") ?? 0) }.prefix(5)
        if !slow.isEmpty {
            md += "**Los 5 más lentos:**\n\n" + slow.map { e in
                "- \(num(d(e, "total_s") ?? 0)) s · \(s(e, "model") ?? "?") · \(Int(d(e, "words") ?? 0)) palabras" + (s(e, "text").map { ": «\($0.prefix(80))»" } ?? "")
            }.joined(separator: "\n") + "\n"
        }
        return md
    }
}
