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

    /// Las pruebas (--transcribe, --cleantest) no escriben en tu registro de uso.
    nonisolated(unsafe) static var off = false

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
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data + Data("\n".utf8))
        }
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

    static func events(days: Int) -> [[String: Any]] {
        let since = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-Double(max(1, days) - 1) * 86_400)
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }
            .filter { dayFormat.date(from: $0.deletingPathExtension().lastPathComponent).map { $0 >= since } ?? false }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var out: [[String: Any]] = []
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                if let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] { out.append(o) }
            }
        }
        return out
    }

    /// Cuántos dictados hay registrados y desde cuándo (para Ajustes).
    static func status() -> (dictations: Int, since: Date?) {
        let all = events(days: 3650)
        let dict = all.filter { $0["e"] as? String == "dictation" }
        return (dict.count, all.compactMap { $0["t"] as? Double }.min().map { Date(timeIntervalSince1970: $0) })
    }

    static func report(days: Int = 7, examples: Bool = true) -> String {
        let all = events(days: days)
        guard !all.isEmpty else {
            return enabled ? "Todavía no hay datos: usa Susurro un rato y vuelve a mirar."
                           : "El registro de uso está apagado (Ajustes › Tus datos › Registro de uso)."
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
        md += "Del \(df.string(from: times.min()!)) al \(df.string(from: times.max()!)) · \(activeDays) días con dictados · "
        md += "versión \(s(of("app_start").last ?? [:], "version") ?? "?")\n\n"

        // Dictado
        let words = dictations.compactMap { d($0, "words") }.reduce(0, +)
        let audio = dictations.compactMap { d($0, "audio_s") }.reduce(0, +)
        let saved = max(0, words / 40 - audio / 60)
        md += "## Dictado\n\n"
        md += "- **\(dictations.count) dictados** · \(thousands(Int(words))) palabras · \(Int((audio / 60).rounded())) min hablando · ~\(Int(saved.rounded())) min ahorrados frente a escribir\n"
        md += "- Desde que sueltas fn hasta el texto pegado: \(stats(dictations.compactMap { d($0, "total_s") }))\n"
        let withAI = dictations.filter { b($0, "ai_needed") }
        let noAI = dictations.filter { !b($0, "ai_needed") }
        md += "  - Sin IA (no hacía falta corregir): \(noAI.count) · \(stats(noAI.compactMap { d($0, "total_s") }))\n"
        md += "  - Con IA: \(withAI.count) · \(stats(withAI.compactMap { d($0, "total_s") }))\n"
        md += "- Reconocimiento de voz (tras soltar fn): \(stats(dictations.compactMap { d($0, "asr_s") }))\n"
        let starts = all.filter { ["dictation", "dictation_empty", "dictation_cancelled"].contains(s($0, "e") ?? "") && $0["mic_s"] != nil }
        if !starts.isEmpty {
            md += "- Al presionar fn (\(starts.count) veces): Susurro se entera \(stats(starts.compactMap { d($0, "key_lag_s") }))"
            md += " · píldora \(stats(starts.compactMap { d($0, "pill_s") })) · micrófono \(stats(starts.compactMap { d($0, "mic_s") }))\n"
        }
        let edits = of("edit_check")
        let checked = edits.filter { s($0, "outcome") != "no se pudo leer" }
        // Antes de que existiera "end", enviar el mensaje (la caja queda vacía) se contaba como borrar todo.
        let corrected = checked.filter { s($0, "outcome") == "corregido" && !(s($0, "edited") ?? "x").trimmed.isEmpty }
        md += "- **Los corregiste a mano después de pegar: \(corrected.count) de \(checked.count) revisables (\(pct(corrected.count, checked.count)))**"
        md += edits.count > checked.count ? " · en \(edits.count - checked.count) no se pudo leer el campo (apps que no lo permiten)\n" : "\n"
        md += "- Cancelados: \(of("dictation_cancelled").count) · Sin voz: \(of("dictation_empty").count)\n\n"

        // IA
        md += "## IA\n\n| Modelo | Dictados con IA | Aceptados | Descartados por el freno | Errores | Tiempo de la IA |\n|---|---|---|---|---|---|\n"
        let byModel = Dictionary(grouping: withAI) { s($0, "model") ?? "?" }
        for (model, list) in byModel.sorted(by: { $0.value.count > $1.value.count }) {
            let used = list.filter { b($0, "ai_used") }.count
            let rejected = list.filter { b($0, "ai_rejected") }.count
            let errors = list.filter { s($0, "ai_error") != nil }.count
            md += "| \(model) | \(list.count) | \(pct(used, list.count)) | \(rejected) | \(errors) | \(stats(list.compactMap { d($0, "ai_s") })) |\n"
        }
        let loads = of("model_load")
        md += "\n- Cargas del modelo: \(loads.count) · \(stats(loads.compactMap { d($0, "seconds") }))\n"
        md += "- Pausas por inactividad (memoria liberada): \(of("model_unload").filter { s($0, "reason") == "inactividad" }.count)\n"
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
            md += "## Recursos (cada 10 min)\n\n"
            md += "- Memoria de Susurro: mediana \(num(mem[mem.count / 2])) GB · máx. \(num(mem.last ?? 0)) GB\n"
            if !cpu.isEmpty { md += "- CPU promedio por intervalo: mediana \(num(cpu[cpu.count / 2], 1)) % · máx. \(num(cpu.last ?? 0, 1)) %\n" }
            md += "\n"
        }

        // Reuniones
        let meetings = of("meeting")
        if !meetings.isEmpty {
            md += "## Reuniones\n\n- \(meetings.count) \(meetings.count == 1 ? "reunión" : "reuniones") · \(Int(meetings.compactMap { d($0, "minutes") }.reduce(0, +))) min · "
            md += "resumen: \(stats(meetings.compactMap { d($0, "summary_s") }))\n\n"
        }

        // Diccionario y apps
        let sugg = of("suggestion")
        md += "## Diccionario\n\n- Sugerencias: \(of("edit_check").compactMap { $0["suggested"] as? [Any] }.reduce(0) { $0 + $1.count }) ofrecidas · "
        md += "\(sugg.filter { s($0, "action") == "agregada" }.count) agregadas · \(sugg.filter { s($0, "action") == "ignorada" }.count) ignoradas\n\n"
        let apps = Dictionary(grouping: dictations) { s($0, "app") ?? "?" }.map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }
        md += "## Dónde dictas\n\n" + apps.prefix(8).map { "- \($0.0): \($0.1) (\(pct($0.1, dictations.count)))" }.joined(separator: "\n") + "\n\n"

        guard examples else { return md }
        md += "## Para revisar juntos\n\n"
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
                "- \(num(d(e, "total_s") ?? 0)) s · \(s(e, "model") ?? "?") · \(Int(d(e, "words") ?? 0)) palabras" + (s(e, "text").map { " · «\($0.prefix(80))»" } ?? "")
            }.joined(separator: "\n") + "\n"
        }
        return md
    }
}
