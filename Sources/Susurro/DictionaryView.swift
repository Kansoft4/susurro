import SwiftUI

struct DictionaryView: View {
    @AppStorage(PrefKey.dictionary) private var raw = ""
    @AppStorage(PrefKey.learnCorrections) private var learn = true
    @ObservedObject private var auto = AutoDictionary.shared
    @State private var word = ""
    @State private var replacement = ""

    private var entries: [String] {
        raw.split(separator: "\n").map { $0.trimmed }.filter { !$0.isEmpty }
    }

    var body: some View {
        Page {
            PageHeader(title: "Diccionario",
                       subtitle: "Nombres, marcas y palabras que Susurro debe escribir siempre igual. También puedes cambiar lo que oye por otra cosa.")
            if !auto.suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    SectionLabel(text: "Sugerencias · aprendidas de tus correcciones")
                    Card(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(auto.suggestions.enumerated()), id: \.element.id) { index, s in
                                if index > 0 { Hairline() }
                                SuggestionRow(suggestion: s)
                            }
                        }
                    }
                }
            }
            Card(padding: 14) {
                HStack(spacing: 10) {
                    TextField("Palabra o nombre (ej. Next.js)", text: $word)
                        .textFieldStyle(.plain).font(.system(size: 13.5))
                        .onSubmit(add)
                    Image(systemName: "arrow.right").font(.system(size: 11)).foregroundStyle(Theme.faint)
                    TextField("Escribir como (opcional)", text: $replacement)
                        .textFieldStyle(.plain).font(.system(size: 13.5))
                        .onSubmit(add)
                    Button("Agregar", action: add)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(word.trimmed.isEmpty)
                }
                // 14 + 4 = 18, como las filas de abajo: el campo y «Agregar» quedan alineados con la lista y las sugerencias.
                .padding(.horizontal, 4)
            }
            if learn && auto.suggestions.isEmpty {
                Label("Susurro aprende de ti: si corriges a mano un nombre o una marca justo después de dictar, te lo propondrá aquí.",
                      systemImage: "sparkles")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if entries.isEmpty {
                Text("Aún no hay palabras. Agrega nombres de personas, marcas o términos técnicos que uses seguido.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            } else {
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                            if index > 0 { Hairline() }
                            DictionaryRow(entry: entry) { remove(at: index) }
                        }
                    }
                }
            }
        }
    }

    private func add() {
        let w = word.trimmed, r = replacement.trimmed
        guard !w.isEmpty else { return }
        // Una entrada con el mismo lado izquierdo reemplaza a la anterior: así se corrige un error de tipeo
        // y no quedan duplicados ni dos reglas para lo mismo (ganaría la primera).
        let left = w.lowercased()
        var list = entries.filter { ($0.components(separatedBy: "->").first?.trimmed.lowercased() ?? "") != left }
        list.append(r.isEmpty ? w : "\(w) -> \(r)")
        raw = list.joined(separator: "\n")
        word = ""
        replacement = ""
    }

    private func remove(at index: Int) {
        var list = entries
        guard list.indices.contains(index) else { return }
        list.remove(at: index)
        raw = list.joined(separator: "\n")
    }
}

private struct DictionaryRow: View {
    let entry: String
    let onDelete: () -> Void
    @State private var hovering = false
    /// Con el teclado (Tab) el botón también aparece, no solo al pasar el mouse.
    @FocusState private var focused: Bool

    var body: some View {
        let parts = entry.components(separatedBy: "->").map { $0.trimmed }
        HStack(spacing: 10) {
            if parts.count == 2 {
                Text(parts[0]).foregroundStyle(Theme.muted)
                Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(Theme.faint)
                Text(parts[1]).foregroundStyle(Theme.ink).fontWeight(.medium)
            } else {
                Text(entry).foregroundStyle(Theme.ink).fontWeight(.medium)
            }
            Spacer()
            Button(action: onDelete) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .opacity(hovering || focused ? 1 : 0)
            .help("Quitar del Diccionario")
            .accessibilityLabel("Quitar \(entry)")
        }
        .font(.system(size: 13.5))
        .padding(.horizontal, 18).padding(.vertical, 11)
        .onHover { hovering = $0 }
    }
}

private struct SuggestionRow: View {
    let suggestion: AutoDictionary.Suggestion

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "sparkles").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if suggestion.isSpelling {
                        Text("Escribir siempre").foregroundStyle(Theme.muted)
                        Text(suggestion.to).foregroundStyle(Theme.ink).fontWeight(.semibold)
                    } else {
                        Text(suggestion.from).foregroundStyle(Theme.muted)
                        Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(Theme.faint)
                        Text(suggestion.to).foregroundStyle(Theme.ink).fontWeight(.semibold)
                    }
                }
                .font(.system(size: 13.5))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            }
            Spacer(minLength: 10)
            Button("Ignorar") { AutoDictionary.shared.ignore(suggestion) }.buttonStyle(SecondaryButtonStyle())
            Button("Agregar") { AutoDictionary.shared.accept(suggestion) }.buttonStyle(PrimaryButtonStyle())
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var detail: String {
        var parts = ["Lo corregiste a mano" + (suggestion.app.map { " en \($0)" } ?? "")]
        parts.append(suggestion.date.formatted(.relative(presentation: .named).locale(Locale(identifier: "es"))))
        if suggestion.count > 1 { parts.append("\(suggestion.count) veces") }
        return parts.joined(separator: " · ")
    }
}
