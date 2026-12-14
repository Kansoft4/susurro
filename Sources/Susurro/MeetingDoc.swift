import Foundation

/// Una reunión guardada como Markdown. El .md es la única fuente de verdad:
/// lo leen la app, Claude (vía MCP) y tú en cualquier editor.
struct MeetingDoc: Identifiable, Hashable {
    struct Line: Hashable {
        var time: String
        var speaker: String
        var text: String
    }

    var id: String
    var url: URL
    var title: String
    var date: Date
    var minutes: Int
    var summary: String
    var transcript: [Line]
    var markdown: String

    /// Primera frase útil del resumen, para listas.
    var snippet: String {
        for raw in summary.split(separator: "\n") {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            for prefix in ["- [ ] ", "- [x] ", "- ", "* "] where line.hasPrefix(prefix) {
                line = String(line.dropFirst(prefix.count))
            }
            return line
        }
        return transcript.first?.text ?? ""
    }

    /// Una sola vez: se compilaban en cada archivo, en cada recarga de la lista.
    private static let lineRegex = try! NSRegularExpression(pattern: #"^\*\*\[(\d{2}:\d{2}:\d{2})\] ([^:*]+):\*\* ?(.*)$"#)
    /// "2026-12-13 09.30": el comienzo del nombre de cada archivo (también al crearlo).
    static let idFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH.mm"
        return df
    }()

    static func all() -> [MeetingDoc] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.meetings, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "md" }
            .compactMap(load)
            .sorted { $0.date > $1.date }
    }

    static func load(_ url: URL) -> MeetingDoc? {
        guard let md = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let id = url.deletingPathExtension().lastPathComponent
        let lines = md.components(separatedBy: "\n")
        let title = lines.first { $0.hasPrefix("# ") }.map { String($0.dropFirst(2)).trimmed } ?? id
        let date = dateFromID(id)
            ?? (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        var minutes = 0
        if let r = md.range(of: #"Duración(?: aprox\.)?: \d+ min"#, options: .regularExpression) {
            minutes = Int(md[r].filter(\.isNumber)) ?? 0
        }
        var transcript: [Line] = []
        for l in lines {
            let ns = l as NSString
            if let m = lineRegex.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) {
                transcript.append(Line(time: ns.substring(with: m.range(at: 1)),
                                       speaker: ns.substring(with: m.range(at: 2)),
                                       text: ns.substring(with: m.range(at: 3))))
            }
        }
        return MeetingDoc(id: id, url: url, title: title, date: date, minutes: minutes,
                          summary: section(md, from: "## Resumen", to: "## Transcripción"),
                          transcript: transcript, markdown: md)
    }

    static func dateFromID(_ id: String) -> Date? {
        idFormatter.date(from: String(id.prefix(16)))
    }

    private static func section(_ md: String, from start: String, to end: String) -> String {
        guard let a = md.range(of: start) else { return "" }
        let rest = md[a.upperBound...]
        let body = rest.range(of: end).map { rest[..<$0.lowerBound] } ?? rest
        return String(body).trimmed
    }
}
