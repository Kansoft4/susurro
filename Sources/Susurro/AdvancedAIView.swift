import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Modelo (Ajustes › Corrección con IA): el único lugar donde se elige la IA

/// "[Ligero | Medio | Pesado | Tu IA]" con sus números a la vista. Un modo que falta descargar muestra
/// cuánto pesa y un botón para descargarlo y usarlo. "Tu IA" activa tu .gguf, tu servidor o Apple Intelligence.
struct AIPickerRow: View {
    @ObservedObject var llm: LLMService
    @ObservedObject var models: ModelStore
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue
    @AppStorage(PrefKey.ownAI) private var ownAI = ""
    @AppStorage(PrefKey.showAdvanced) private var showMore = false
    @State private var pending: String?
    static let own = "tu-ia"

    private var tiers: [ModelStore.Model] { models.visibleCatalog }
    private var activeID: String {
        if engine == Engine.local.rawValue, tiers.contains(where: { $0.id == models.selectedID }) { return models.selectedID }
        return Self.own
    }
    private var shownID: String { pending ?? activeID }
    private var base: ModelStore.Model { ModelStore.catalog.first { $0.id == ModelStore.defaultID }! }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Modelo").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                    Text(detail).font(.system(size: 12)).foregroundStyle(detailIsProblem ? Theme.amber : Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Picker("", selection: Binding(get: { shownID }, set: { choose($0) })) {
                    ForEach(tiers) { Text($0.tier).tag($0.id) }
                    Text("Tu IA").tag(Self.own)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if pending == Self.own {
                Text("Aún no tienes tu propia IA. Elígela abajo en «Más opciones de IA»: un modelo .gguf, un servidor o API, o Apple Intelligence.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            } else if let m = models.model(for: shownID), shownID != Self.own, models.state(for: m.id) != .ready {
                download(m)
            }
            if let error = llm.lastError {
                Label("Último problema: \(error). Se pegó tu texto sin corregir.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .onChange(of: models.selectedID) { if pending == models.selectedID { pending = nil } }
        .onChange(of: engine) { if pending == Self.own, engine != Engine.local.rawValue || models.selectedID == ModelStore.customID { pending = nil } }
    }

    @ViewBuilder private func download(_ m: ModelStore.Model) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ChipsRow(items: ModelFacts.chips(for: m, base: base))
            if ModelStore.macRAMGB < m.minRAMGB {
                Text("Tu Mac tiene \(ModelStore.macRAMGB) GB de memoria: este modo puede ir lento.")
                    .font(.system(size: 12)).foregroundStyle(Theme.amber)
            }
            switch models.state(for: m.id) {
            case .missing:
                HStack(spacing: 8) {
                    Button {
                        UserDefaults.standard.set(Engine.local.rawValue, forKey: PrefKey.engine)
                        models.useAfterDownload = m.id
                        models.download(m.id)
                    } label: {
                        Label("Descargar y usar · \(models.sizeText(for: m))", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(models.downloadingID != nil && models.downloadingID != m.id)
                    if pending != nil {
                        Button("Cancelar") { pending = nil }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            case .downloading(let received, let total):
                DownloadBar(received: received, total: total) { models.cancel() }
            case .verifying:
                Label("Verificando…", systemImage: "checkmark.shield").font(.system(size: 12)).foregroundStyle(Theme.muted)
            case .failed(let message):
                HStack(spacing: 10) {
                    Text(message).font(.system(size: 12)).foregroundStyle(Theme.amber)
                    Button("Reintentar") { models.download(m.id) }.buttonStyle(SecondaryButtonStyle())
                }
            case .ready:
                EmptyView()
            }
        }
    }

    /// Qué IA está en uso y cómo está, en una línea.
    private var detail: String {
        if let p = pending, p != Self.own, let m = models.model(for: p) { return "\(m.tier) usa \(m.name). Falta descargarlo" }
        switch llm.status {
        case .loading: return "Cargando \(models.model.name)…"
        case .sleeping: return "\(models.model.name) en pausa para ahorrar memoria · vuelve al presionar fn"
        case .needsModel: return "Falta descargar \(models.model.name) (\(models.sizeText))"
        case .needsSetup: return "Falta elegir el servidor y el modelo en «Más opciones de IA»"
        case .error(let e): return e
        default: break
        }
        switch Engine(rawValue: engine) ?? .local {
        case .remote:
            guard let c = RemoteLLM.config else { return "Tu servidor o API" }
            return "Tu servidor · \(c.model) · \(RemoteLLM.isCloud(c.baseURL) ? "en la nube (\(c.baseURL.host ?? ""))" : "en tu Mac o tu red")"
        case .apple:
            return "Apple Intelligence · incluida en macOS, sin descargar nada"
        default:
            let m = models.model
            if m.id == ModelStore.customID { return "Tu modelo · \(m.name) · \(models.sizeText(for: m)) · sin medir" }
            var parts = [m.name]
            if let a = m.accuracy { parts.append("acierta \(ModelFacts.pct(a))") }
            if let t = m.seconds { parts.append("\(ModelFacts.es(t)) s por dictado") }
            if let mem = m.memoryGB { parts.append("\(ModelFacts.es(mem)) GB de memoria") }
            if m.id == ModelStore.legacyID { parts.append("el de la 1.4: Medio acierta +22 % más") }
            return parts.joined(separator: " · ")
        }
    }

    private var detailIsProblem: Bool {
        switch llm.status {
        case .error, .needsSetup: return true
        default: return false
        }
    }

    private func choose(_ id: String) {
        if id == Self.own {
            if activateOwn() { pending = nil } else { pending = Self.own; showMore = true }
            return
        }
        if models.state(for: id) == .ready {
            pending = nil
            Task { await llm.useModel(id) }
        } else {
            pending = id == activeID ? nil : id
        }
    }

    /// Vuelve a la última "tu IA" que usaste (o la primera que esté lista).
    private func activateOwn() -> Bool {
        let customReady = models.custom != nil && models.state(for: ModelStore.customID) == .ready
        let remoteReady = RemoteLLM.config != nil
        let appleReady = llm.appleAvailable
        let order = [ownAI, "gguf", "remote", "apple"]
        for choice in order {
            switch choice {
            case "gguf" where customReady: Task { await llm.useModel(ModelStore.customID) }; return true
            case "remote" where remoteReady: Task { await llm.setEngine(.remote) }; return true
            case "apple" where appleReady: Task { await llm.setEngine(.apple) }; return true
            default: continue
            }
        }
        return false
    }
}

/// Las fichas de números, para usar fuera de esta pantalla.
struct ChipsRow: View {
    let items: [Chip]
    var body: some View { Chips(items: items) }
}

// MARK: - Más opciones de IA

/// Cerrado por defecto: comparar los modos (y su espacio en disco) y traer tu propia IA.
struct MoreAISection: View {
    @ObservedObject var llm = AppModel.shared.llm
    @AppStorage(PrefKey.showAdvanced) private var expanded = false
    var forceOpen = false
    private var open: Bool { expanded || forceOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !forceOpen { header }
            if open {
                CompareCard(llm: llm, models: llm.models)
                OwnAICard(llm: llm, models: llm.models)
            }
        }
    }

    private var header: some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() }
        } label: {
            Card(padding: 0) {
                HStack(spacing: 14) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.accent)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Más opciones de IA").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                        Text("Compara los modelos y el espacio que ocupan, o usa tu propio modelo, un servidor o Apple Intelligence")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 18).padding(.vertical, 13)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Comparación (solo para mirar y liberar espacio: el modo se elige arriba)

private struct CompareCard: View {
    @ObservedObject var llm: LLMService
    @ObservedObject var models: ModelStore
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue

    var body: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Comparar modelos").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                    Text("Más grande corrige mejor, pero tarda más. Medido con 24 dictados en español; los porcentajes son frente a Medio. Para cambiar, usa «Modelo» arriba.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                ForEach(models.visibleCatalog) { m in
                    Hairline()
                    TierRow(llm: llm, models: models, model: m,
                            inUse: engine == Engine.local.rawValue && models.selectedID == m.id)
                }
            }
        }
    }
}

private struct TierRow: View {
    @ObservedObject var llm: LLMService
    @ObservedObject var models: ModelStore
    let model: ModelStore.Model
    let inUse: Bool
    @State private var confirmDelete = false

    private var base: ModelStore.Model { ModelStore.catalog.first { $0.id == ModelStore.defaultID }! }
    private var state: ModelStore.State { models.state(for: model.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(model.tier.uppercased()).font(.system(size: 12, weight: .bold)).kerning(0.6).foregroundStyle(Theme.ink)
                    if model.id == ModelStore.defaultID { Badge(text: "Recomendado") }
                    Spacer()
                    status
                }
                Text("\(model.name) · \(model.summary)")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Chips(items: ModelFacts.chips(for: model, base: base) + [Chip(text: "\(models.sizeText(for: model)) en disco")])
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .confirmationDialog("¿Borrar \(model.name)? Libera \(models.sizeText(for: model)); puedes volver a descargarlo.",
                            isPresented: $confirmDelete) {
            Button("Borrar modelo", role: .destructive) { Task { await llm.deleteModel(model.id) } }
        }
    }

    @ViewBuilder private var status: some View {
        switch state {
        case .ready where inUse:
            Label("En uso", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.green)
        case .ready:
            HStack(spacing: 8) {
                Text("Descargado").font(.system(size: 12)).foregroundStyle(Theme.muted)
                Button("Borrar") { confirmDelete = true }.buttonStyle(SecondaryButtonStyle())
            }
        case .downloading(let r, let t):
            Text("Descargando \(Int(t > 0 ? Double(r) / Double(t) * 100 : 0)) %").font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted)
        case .verifying:
            Text("Verificando…").font(.system(size: 12)).foregroundStyle(Theme.muted)
        case .missing, .failed:
            Text("No descargado").font(.system(size: 12)).foregroundStyle(Theme.faint)
        }
    }
}

/// Los números de cada modo, en palabras que se entienden de un vistazo.
enum ModelFacts {
    static func chips(for m: ModelStore.Model, base: ModelStore.Model) -> [Chip] {
        var out: [Chip] = []
        if let acc = m.accuracy {
            out.append(Chip(text: "Acierta \(Int((acc * 100).rounded())) %", strong: true))
            if m.id != base.id, let b = base.accuracy, b > 0 {
                let rel = (acc / b - 1) * 100
                let sign = rel >= 0 ? "+" : "−"
                out.append(Chip(text: "\(sign)\(Int(abs(rel).rounded())) % aciertos vs. Medio", tone: rel >= 0 ? .good : .bad))
            }
        }
        if let s = m.seconds {
            var text = "\(es(s)) s por dictado"
            if m.id != base.id, let b = base.seconds, b > 0 {
                let ratio = s / b
                if ratio < 0.87 { text += " · \(es(1 / ratio))× más rápido" } else if ratio > 1.15 { text += " · \(es(ratio))× más lento" }
            }
            out.append(Chip(text: text))
        }
        if let mem = m.memoryGB { out.append(Chip(text: "\(es(mem)) GB de memoria")) }
        if out.isEmpty { out.append(Chip(text: "Sin medir")) }
        return out
    }

    static func pct(_ a: Double?) -> String { a.map { "\(Int(($0 * 100).rounded())) %" } ?? "—" }

    static func es(_ d: Double, _ digits: Int = 1) -> String {
        String(format: "%.\(digits)f", d).replacingOccurrences(of: ".", with: ",")
    }
}

struct Chip: Hashable {
    enum Tone { case plain, good, bad }
    let text: String
    var strong = false
    var tone: Tone = .plain
}

private struct Chips: View {
    let items: [Chip]

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(items, id: \.self) { chip in
                Text(chip.text)
                    .font(.system(size: 11.5, weight: chip.strong ? .semibold : .medium))
                    .foregroundStyle(color(chip))
                    .padding(.horizontal, 8).padding(.vertical, 3.5)
                    .background(Capsule().fill(Theme.hover.opacity(0.7)))
                    .fixedSize()
            }
        }
    }

    private func color(_ chip: Chip) -> Color {
        switch chip.tone {
        case .good: return Theme.green
        case .bad: return Theme.amber
        case .plain: return chip.strong ? Theme.ink : Theme.muted
        }
    }
}

/// Fila que salta a la siguiente línea cuando no cabe.
private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.items.isEmpty {
                rows.append(current)
                current = ([i], size.width, size.height)
            } else {
                current = (current.items + [i], needed, max(current.height, size.height))
            }
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

private struct Badge: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.onBrand)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(Theme.brand))
    }
}

private struct RadioMark: View {
    let on: Bool
    var body: some View {
        ZStack {
            Circle().strokeBorder(on ? Color.clear : Theme.faint, lineWidth: 1.5)
            if on {
                Circle().fill(Theme.brand)
                Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Theme.onBrand)
            }
        }
        .frame(width: 18, height: 18)
    }
}

struct DownloadBar: View {
    let received: Int64
    let total: Int64
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressBar(value: total > 0 ? Double(received) / Double(total) : 0)
            HStack {
                Text("Descargando… \(Int((total > 0 ? Double(received) / Double(total) : 0) * 100)) %")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) de \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).monospacedDigit()
                Spacer()
                Button("Cancelar", action: cancel).buttonStyle(SecondaryButtonStyle())
            }
        }
    }
}

// MARK: - Tu propia IA

private struct OwnAICard: View {
    @ObservedObject var llm: LLMService
    @ObservedObject var models: ModelStore
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue
    @AppStorage(PrefKey.remotePreset) private var presetID = "ollama"
    @AppStorage(PrefKey.remoteURL) private var url = "http://localhost:11434/v1"
    @AppStorage(PrefKey.remoteModel) private var model = ""
    @AppStorage(PrefKey.remoteCloudOK) private var cloudOK = false
    @State private var link = ""
    @State private var linkError: String?
    @State private var key = ""
    @State private var available: [String] = []
    @State private var listError: String?
    @State private var testing = false
    @State private var testResult: (ok: Bool, text: String, seconds: Double)?
    @State private var askCloud = false
    @State private var confirmForget = false

    private var preset: RemoteLLM.Preset { RemoteLLM.presets.first { $0.id == presetID } ?? RemoteLLM.presets[0] }
    private var baseURL: URL? { RemoteLLM.normalized(url) }
    private var isCloud: Bool { baseURL.map(RemoteLLM.isCloud) ?? false }
    private var config: RemoteLLM.Config? {
        guard let baseURL, !model.trimmed.isEmpty else { return nil }
        return RemoteLLM.Config(baseURL: baseURL, model: model.trimmed, apiKey: key.isEmpty ? nil : key, presetID: presetID)
    }

    var body: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tu propia IA").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                    Text("Para ir más allá: un modelo que ya tienes, un servicio que prefieras o Apple Intelligence. Lo que elijas aquí queda como «Tu IA» en Modelo. No están medidos: si responden raro, Susurro pega tu texto sin corregir.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                Hairline()
                fileSection.padding(.horizontal, 18).padding(.vertical, 14)
                Hairline()
                serverSection.padding(.horizontal, 18).padding(.vertical, 14)
                if #available(macOS 26, *) {
                    Hairline()
                    appleSection.padding(.horizontal, 18).padding(.vertical, 14)
                }
            }
        }
        .onAppear { key = Secrets.get(presetID) ?? "" }
        .alert("Tus dictados saldrán de tu Mac", isPresented: $askCloud) {
            Button("Usar igual") { cloudOK = true; activate() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Con \(baseURL?.host ?? "este servicio"), cada dictado que necesite corrección y los resúmenes de tus reuniones se envían a ese servicio. El audio no sale: solo el texto. Lo que pase allí depende de sus términos.")
        }
        .confirmationDialog(models.custom?.localPath == nil ? "¿Borrar tu modelo descargado?" : "¿Dejar de usar este archivo? No se borra de tu Mac.",
                            isPresented: $confirmForget) {
            Button(models.custom?.localPath == nil ? "Borrar" : "Quitar", role: .destructive) {
                Task { await llm.deleteModel(ModelStore.customID) }
            }
        }
    }

    // Archivo .gguf o enlace de Hugging Face
    @ViewBuilder private var fileSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "shippingbox").foregroundStyle(Theme.muted)
                Text("Modelo .gguf").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
                Text("en tu Mac, sin internet").font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
            if let custom = models.custom {
                let inUse = engine == Engine.local.rawValue && models.selectedID == ModelStore.customID
                HStack(spacing: 10) {
                    RadioMark(on: inUse)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(custom.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink)
                            .lineLimit(1).truncationMode(.middle)
                        Text("\(models.sizeText(for: custom)) · \(custom.summary)").font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    switch models.state(for: ModelStore.customID) {
                    case .downloading(let r, let t):
                        Text("\(Int(t > 0 ? Double(r) / Double(t) * 100 : 0)) %").font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted)
                        Button("Cancelar") { models.cancel() }.buttonStyle(SecondaryButtonStyle())
                    case .verifying:
                        ProgressView().controlSize(.small)
                    case .ready:
                        if inUse {
                            Label("En uso", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.green)
                        } else {
                            Button("Usar") { Task { await llm.useModel(ModelStore.customID) } }.buttonStyle(PrimaryButtonStyle())
                        }
                    case .missing:
                        Text("No encuentro el archivo").font(.system(size: 12)).foregroundStyle(Theme.amber)
                    case .failed(let m):
                        Text(m).font(.system(size: 12)).foregroundStyle(Theme.amber).lineLimit(2)
                    }
                    Button(custom.localPath == nil ? "Borrar" : "Quitar") { confirmForget = true }.buttonStyle(SecondaryButtonStyle())
                }
                if case .downloading(let r, let t) = models.state(for: ModelStore.customID) {
                    ProgressBar(value: t > 0 ? Double(r) / Double(t) : 0)
                }
            }
            HStack(spacing: 8) {
                Button { pickFile() } label: { Label("Elegir archivo…", systemImage: "folder") }
                    .buttonStyle(SecondaryButtonStyle())
                Text("o").font(.system(size: 12)).foregroundStyle(Theme.faint)
                Field(placeholder: "Enlace de Hugging Face (huggingface.co/…)", text: $link)
                Button("Descargar") { downloadLink() }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(link.trimmed.isEmpty || models.downloadingID != nil)
            }
            if let linkError {
                Text(linkError).font(.system(size: 12)).foregroundStyle(Theme.amber)
            }
        }
    }

    // Servidor compatible con OpenAI
    @ViewBuilder private var serverSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "server.rack").foregroundStyle(Theme.muted)
                Text("Servidor o API").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
                Text("compatible con OpenAI").font(.system(size: 12)).foregroundStyle(Theme.faint)
                Spacer()
                if baseURL != nil {
                    Label(isCloud ? "En la nube: tu texto sale de tu Mac" : "En tu Mac: nada sale",
                          systemImage: isCloud ? "icloud" : "lock.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isCloud ? Theme.amber : Theme.green)
                }
            }
            HStack(spacing: 8) {
                Picker("", selection: $presetID) {
                    ForEach(RemoteLLM.presets) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().fixedSize()
                Field(placeholder: "Dirección, por ejemplo http://localhost:11434/v1", text: $url)
            }
            Text(preset.hint).font(.system(size: 11.5)).foregroundStyle(Theme.muted)
            HStack(spacing: 8) {
                Field(placeholder: "Modelo, por ejemplo gemma3:4b", text: $model)
                Menu {
                    if available.isEmpty {
                        Text(listError ?? "Sin modelos")
                    } else {
                        ForEach(available, id: \.self) { m in Button(m) { model = m } }
                    }
                } label: { Text("Ver modelos") }
                .menuStyle(.borderlessButton).fixedSize()
                .simultaneousGesture(TapGesture().onEnded { Task { await loadModels() } })
            }
            if preset.needsKey || presetID == "custom" {
                HStack(spacing: 8) {
                    SecureField("Clave de API (se guarda en el Llavero)", text: $key)
                        .textFieldStyle(.plain).font(.system(size: 12.5))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.bg))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line))
                        .onSubmit { Secrets.set(key, for: presetID) }
                }
            }
            HStack(spacing: 8) {
                Button {
                    Task { await test() }
                } label: {
                    if testing { ProgressView().controlSize(.small) } else { Text("Probar") }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(config == nil || testing)
                if engine == Engine.remote.rawValue {
                    Label("En uso", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.green)
                } else {
                    Button("Usar esta IA") {
                        if isCloud && !cloudOK { askCloud = true } else { activate() }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(config == nil)
                }
            }
            if let r = testResult {
                Text(r.ok ? "✓ \(ModelFacts.es(r.seconds)) s · «\(r.text)»" : "✗ \(r.text)")
                    .font(.system(size: 12)).foregroundStyle(r.ok ? Theme.green : Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: presetID) {
            if presetID != "custom" { url = preset.url }
            model = ""
            available = []
            testResult = nil
            key = Secrets.get(presetID) ?? ""
        }
        .onChange(of: key) { Secrets.set(key, for: presetID) }
        .onChange(of: url) { available = []; testResult = nil }
    }

    // Apple Intelligence (macOS 26): sin descargar nada, si el Mac la tiene activada.
    @ViewBuilder private var appleSection: some View {
        HStack(spacing: 10) {
            Image(systemName: "apple.logo").foregroundStyle(Theme.muted)
            VStack(alignment: .leading, spacing: 2) {
                Text("Apple Intelligence").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(llm.appleAvailable ? "Incluida en macOS: no descarga nada y no sale de tu Mac"
                                        : "No está activada en este Mac (Ajustes del Sistema › Apple Intelligence)")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            if engine == Engine.apple.rawValue {
                Label("En uso", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.green)
            } else if llm.appleAvailable {
                Button("Usar") { Task { await llm.setEngine(.apple) } }.buttonStyle(PrimaryButtonStyle())
            } else {
                Button("Abrir Ajustes") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func activate() {
        Secrets.set(key, for: presetID)
        Task { await llm.setEngine(.remote) }
    }

    private func test() async {
        guard let config else { return }
        Secrets.set(key, for: presetID)
        testing = true
        testResult = await llm.testRemote(config)
        testing = false
    }

    private func loadModels() async {
        guard let baseURL else { listError = "Escribe primero la dirección"; return }
        do {
            available = try await RemoteLLM.listModels(baseURL: baseURL, apiKey: key.isEmpty ? nil : key)
            listError = available.isEmpty ? "El servidor no tiene modelos" : nil
        } catch {
            available = []
            listError = error.localizedDescription
        }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        panel.allowsMultipleSelection = false
        panel.message = "Elige un modelo .gguf (de LM Studio, Ollama, Hugging Face…)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        models.useFile(url)
        Task { await llm.useModel(ModelStore.customID) }
    }

    private func downloadLink() {
        linkError = nil
        let text = link
        Task {
            do {
                UserDefaults.standard.set(Engine.local.rawValue, forKey: PrefKey.engine)
                UserDefaults.standard.set("gguf", forKey: PrefKey.ownAI)
                try await models.downloadLink(text)
                link = ""
            } catch {
                linkError = error.localizedDescription
            }
        }
    }
}

private struct Field: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain).font(.system(size: 12.5))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line))
    }
}
