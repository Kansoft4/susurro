import SwiftUI

struct DictionaryView: View {
    @AppStorage(PrefKey.dictionary) private var raw = ""
    @State private var word = ""
    @State private var replacement = ""

    private var entries: [String] {
        raw.split(separator: "\n").map { $0.trimmed }.filter { !$0.isEmpty }
    }

    var body: some View {
        Page {
            PageHeader(title: "Diccionario",
                       subtitle: "Nombres, marcas y palabras que Susurro debe escribir siempre igual. También puedes cambiar lo que oye por otra cosa.")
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
        raw = (entries + [r.isEmpty ? w : "\(w) -> \(r)"]).joined(separator: "\n")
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
            .opacity(hovering ? 1 : 0)
        }
        .font(.system(size: 13.5))
        .padding(.horizontal, 18).padding(.vertical, 11)
        .onHover { hovering = $0 }
    }
}
