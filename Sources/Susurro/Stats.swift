import Foundation

/// Un dictado, sin su texto: lo justo para las estadísticas. Se guarda en estadisticas.jsonl,
/// sin límite (el historial con texto guarda solo los últimos 200).
struct DictationStat: Codable, Hashable {
    var date: Date
    var words: Int
    var audio: Double?
    var usedAI: Bool
    var app: String?
    var fillers: [String: Int]?   // muletillas que se quitaron ("eh": 2)
    var selfCorrections: Int?     // "no, perdón", "mentira"… que se aplicaron
    var latency: Double?          // desde que sueltas fn hasta el texto pegado
}

@MainActor
final class StatsStore: ObservableObject {
    static let shared = StatsStore()
    @Published private(set) var items: [DictationStat] = []
    private var url: URL { Paths.support.appending(path: "estadisticas.jsonl") }
    private let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }()
    private let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()

    /// Lee el archivo; la primera vez lo arma con el historial que ya existe.
    func load(history: [HistoryItem]) {
        if FileManager.default.fileExists(atPath: url.path) {
            // Lectura tolerante: un byte roto (corte a mitad de una escritura) no puede borrar meses de estadísticas.
            let text = String(decoding: (try? Data(contentsOf: url)) ?? Data(), as: UTF8.self)
            items = text.split(separator: "\n").compactMap { try? decoder.decode(DictationStat.self, from: Data($0.utf8)) }
            return
        }
        items = history.reversed().map { Self.stat(raw: $0.raw, text: $0.text, date: $0.date, audio: $0.audioSeconds,
                                                   usedAI: $0.usedAI, app: nil, latency: nil) }
        let lines = items.compactMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        try? (lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).write(to: url, atomically: true, encoding: .utf8)
    }

    func record(_ stat: DictationStat) {
        items.append(stat)
        guard let data = try? encoder.encode(stat) else { return }
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forUpdating: url) else { return }
        defer { try? handle.close() }
        let newline = Data("\n".utf8)
        var line = data + newline
        // Si la última línea quedó cortada (sin "\n"), se cierra primero: si no, esta se pegaría a la rota
        // y se perderían las dos.
        if let end = try? handle.seekToEnd(), end > 0 {
            try? handle.seek(toOffset: end - 1)
            if let last = try? handle.read(upToCount: 1), last != newline { line = newline + line }
            _ = try? handle.seekToEnd()
        }
        try? handle.write(contentsOf: line)
    }

    func clear() {
        items = []
        try? FileManager.default.removeItem(at: url)
    }

    nonisolated static func stat(raw: String, text: String, date: Date, audio: Double?, usedAI: Bool,
                                 app: String?, latency: Double?) -> DictationStat {
        DictationStat(date: date, words: TextUtil.words(text).count, audio: audio, usedAI: usedAI, app: app,
                      fillers: TextUtil.removedFillers(raw: raw, text: text), selfCorrections: usedAI ? TextUtil.selfCorrections(in: raw) : 0,
                      latency: latency)
    }
}

/// Los números de la pantalla Estadísticas, calculados para un período.
struct StatsSummary {
    static let typingWPM = 40.0

    var dictations = 0
    var words = 0
    var speakingMinutes = 0.0
    var savedMinutes = 0.0
    var wpm: Int?
    var streak = 0
    var bestStreak = 0
    var perDay: [(day: Date, words: Int)] = []
    var perHour: [Int] = Array(repeating: 0, count: 24)
    var apps: [(name: String, count: Int)] = []
    var appsTracked = 0
    var aiShare: Double = 0
    var fillers: [(word: String, count: Int)] = []
    var fillersTotal = 0
    var selfCorrections = 0
    var latencyNoAI: Double?
    var latencyAI: Double?
    var longest = 0
    var bestDay: (day: Date, words: Int)?
    var averageWords = 0
    var topWords: [(word: String, count: Int)] = []
    var meetings = 0
    var meetingMinutes = 0

    init() {}

    init(stats all: [DictationStat], history: [HistoryItem], meetings docs: [MeetingDoc], days: Int?) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let since = days.map { calendar.date(byAdding: .day, value: -($0 - 1), to: today)! }
        let items = all.filter { since == nil || $0.date >= since! }
        dictations = items.count
        words = items.reduce(0) { $0 + $1.words }
        let timed = items.filter { ($0.audio ?? 0) > 0.8 }
        let audio = timed.reduce(0.0) { $0 + ($1.audio ?? 0) }
        speakingMinutes = items.reduce(0.0) { $0 + ($1.audio ?? 0) } / 60
        savedMinutes = max(0, timed.reduce(0.0) { $0 + Double($1.words) / Self.typingWPM - ($1.audio ?? 0) / 60 })
        if audio > 3 { wpm = Int(Double(timed.reduce(0) { $0 + $1.words }) / audio * 60) }

        // Racha: días seguidos con al menos un dictado (cuenta hasta hoy o ayer).
        let activeDays = Set(all.map { calendar.startOfDay(for: $0.date) })
        // startOfDay en cada paso: donde el cambio de horario es a medianoche (Chile) sumar un día cae a la 1:00.
        func step(_ d: Date, _ n: Int) -> Date { calendar.startOfDay(for: calendar.date(byAdding: .day, value: n, to: d)!) }
        var cursor = activeDays.contains(today) ? today : step(today, -1)
        while activeDays.contains(cursor) { streak += 1; cursor = step(cursor, -1) }
        var run = 0, previous: Date?
        for d in activeDays.sorted() {
            run = previous.map { step($0, 1) == d } == true ? run + 1 : 1
            bestStreak = max(bestStreak, run)
            previous = d
        }

        // Palabras por día (todos los días del período, aunque sean 0).
        var byDay: [Date: Int] = [:]
        for s in items { byDay[calendar.startOfDay(for: s.date), default: 0] += s.words }
        let first = since ?? (items.map(\.date).min().map { calendar.startOfDay(for: $0) } ?? today)
        var day = first
        while day <= today {
            perDay.append((day, byDay[day] ?? 0))
            day = step(day, 1)
        }
        bestDay = byDay.max { $0.value < $1.value }.map { ($0.key, $0.value) }

        for s in items { perHour[calendar.component(.hour, from: s.date)] += s.words }

        let withApp = items.compactMap(\.app)
        appsTracked = withApp.count
        apps = Dictionary(grouping: withApp, by: { $0 }).map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }

        aiShare = items.isEmpty ? 0 : Double(items.filter(\.usedAI).count) / Double(items.count)
        var fill: [String: Int] = [:]
        for s in items { for (w, n) in s.fillers ?? [:] { fill[w, default: 0] += n } }
        fillers = fill.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
        fillersTotal = fill.values.reduce(0, +)
        selfCorrections = items.reduce(0) { $0 + ($1.selfCorrections ?? 0) }
        func median(_ xs: [Double]) -> Double? { let v = xs.sorted(); return v.isEmpty ? nil : v[v.count / 2] }
        latencyNoAI = median(items.filter { !$0.usedAI }.compactMap(\.latency))
        latencyAI = median(items.filter(\.usedAI).compactMap(\.latency))
        longest = items.map(\.words).max() ?? 0
        averageWords = items.isEmpty ? 0 : words / items.count

        // Palabras favoritas: del historial con texto (los últimos 200 dictados).
        var counts: [String: Int] = [:]
        for h in history where since == nil || h.date >= since! {
            for w in TextUtil.words(h.text) where w.count >= 4 && !Self.stopwords.contains(w) && !w.allSatisfy(\.isNumber) {
                counts[w, default: 0] += 1
            }
        }
        topWords = counts.filter { $0.value >= 2 }.map { ($0.key, $0.value) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        topWords = Array(topWords.prefix(14))

        let inRange = docs.filter { since == nil || $0.date >= since! }
        meetings = inRange.count
        meetingMinutes = inRange.reduce(0) { $0 + $1.minutes }
    }

    static let stopwords: Set<String> = [
        "para", "como", "pero", "porque", "cuando", "donde", "este", "esta", "esto", "estos", "estas", "ese", "esa", "eso",
        "esos", "esas", "aquí", "allí", "ahí", "también", "solo", "sólo", "todo", "toda", "todos", "todas", "nada", "algo",
        "mucho", "mucha", "muy", "más", "menos", "bien", "mal", "entonces", "luego", "después", "antes", "ahora", "hoy",
        "mañana", "ayer", "siempre", "nunca", "tengo", "tiene", "tienes", "tenemos", "tienen", "hay", "había", "hacer",
        "hace", "hago", "haces", "hacemos", "puede", "puedo", "puedes", "podemos", "pueden", "quiero", "quiere", "quieres",
        "queremos", "estoy", "está", "estás", "estamos", "están", "sería", "sobre", "entre", "desde", "hasta", "hacia",
        "según", "contra", "tras", "durante", "mediante", "vamos", "voy", "vas", "van", "sea", "son", "fue", "fueron",
        "era", "eran", "ser", "estar", "tener", "decir", "dice", "dijo", "creo", "cree", "parece", "cual", "cuál", "quien",
        "quién", "qué", "cómo", "dónde", "cuándo", "cuánto", "otra", "otro", "otros", "otras", "mismo", "misma", "cada",
        "alguna", "alguno", "algunos", "algunas", "ninguna", "ninguno", "nuestro", "nuestra", "suyo", "suya", "mío", "mía",
        "tuyo", "tuya", "usted", "ustedes", "ellos", "ellas", "nosotros", "vosotros", "porfa", "favor", "gracias", "bueno",
        "pues", "sabes", "mira", "oye", "vale", "listo", "claro", "dale", "with", "that", "this", "have", "from", "they",
        "what", "your", "will", "there", "their", "would", "about", "which", "when", "then", "them", "these", "just",
    ]
}
