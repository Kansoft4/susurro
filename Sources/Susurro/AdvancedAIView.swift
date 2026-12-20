import AppKit
import FoundationModels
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
                // Con nombre para VoiceOver; labelsHidden lo esconde en pantalla.
                Picker("Modelo", selection: Binding(get: { shownID }, set: { choose($0) })) {
                    ForEach(tiers) { Text($0.tier).tag($0.id) }
                    Text("Tu IA").tag(Self.own)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if pending == Self.own {
                Text(appleOffered
                     ? "Aún no tienes tu propia IA. Elígela abajo en «Más opciones de IA»: un modelo .gguf, un servidor o API, o Apple Intelligence."
                     : "Aún no tienes tu propia IA. Elígela abajo en «Más opciones de IA»: un modelo .gguf o un servidor.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            } else if let m = models.model(for: shownID), shownID != Self.own, models.state(for: m.id) != .ready {
                download(m)
            }
            if let error = llm.lastError {
                Label(Self.problemText(error), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .onChange(of: models.selectedID) { if pending == models.selectedID { pending = nil } }
        // Al volver a Ajustes, la descarga de «Descargar y usar» sigue a la vista, con su Cancelar.
        .onAppear {
            if pending == nil, let id = models.useAfterDownload, id != activeID, tiers.contains(where: { $0.id == id }) { pending = id }
        }
        .onChange(of: engine) { if pending == Self.own, engine != Engine.local.rawValue || models.selectedID == ModelStore.customID { pending = nil } }
    }

    @ViewBuilder private func download(_ m: ModelStore.Model) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ChipsRow(items: ModelFacts.chips(for: m, base: base))
            if ModelStore.macRAMGB < m.minRAMGB {
                Text("Tu Mac tiene \(ModelStore.macRAMGB) GB de memoria: este modelo puede ir lento.")
                    .font(.system(size: 12)).foregroundStyle(Theme.amber)
            }
            switch models.state(for: m.id) {
            case .missing:
                HStack(spacing: 8) {
                    Button {
                        models.useAfterDownload = m.id
                        models.download(m.id)
                    } label: {
                        Text("Descargar y usar · \(models.sizeText(for: m))")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(models.downloadingID != nil && models.downloadingID != m.id)
                    if pending != nil {
                        Button("Cancelar") { pending = nil }.buttonStyle(SecondaryButtonStyle())
                    }
                }
                if let other = models.downloadingID, other != m.id, let om = models.model(for: other) {
                    Text("Espera a que termine la descarga de \(ModelStore.shortName(om)).")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            case .downloading(let received, let total):
                DownloadBar(received: received, total: total) { models.cancel() }
            case .verifying:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Verificando…").font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            case .failed(let message):
                HStack(spacing: 10) {
                    Text(message).font(.system(size: 12)).foregroundStyle(Theme.amber)
                    Button("Reintentar") {
                        models.useAfterDownload = m.id   // es «Descargar y usar»: al llegar, se usa
                        models.download(m.id)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(models.downloadingID != nil && models.downloadingID != m.id)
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
        case .needsModel:
            // Tu .gguf de otra carpeta no se descarga: se movió o se desconectó el disco.
            if models.model.url == nil { return "No encuentro tu archivo \(models.model.file)" }
            return "Falta descargar \(models.model.name) (\(models.sizeText))"
        case .needsSetup:
            if let host = RemoteLLM.awaitingConsentHost { return RemoteLLM.consentText(host) }
            return "Falta elegir el servidor y el modelo en «Más opciones de IA»"
        case .error(let e): return e
        default: break
        }
        switch Engine(rawValue: engine) ?? .local {
        case .remote:
            if let host = RemoteLLM.awaitingConsentHost { return RemoteLLM.consentText(host) }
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
            if let ram = ModelFacts.ramGB(m) { parts.append("~\(ModelFacts.es(ram)) GB de memoria") }
            if m.id == ModelStore.legacyID { parts.append("el de la 1.4; Medio acierta un 22 % más") }
            // Espacio que no se parte antes del punto: si la línea no cabe, el «·» no queda al inicio de la siguiente.
            return parts.joined(separator: "\u{00A0}· ")
        }
    }

    private var detailIsProblem: Bool {
        switch llm.status {
        case .error, .needsSetup: return true
        case .needsModel: return models.model.url == nil
        default: return engine == Engine.remote.rawValue && RemoteLLM.awaitingConsentHost != nil
        }
    }

    /// Apple Intelligence solo existe desde macOS 26: antes no se ofrece en los textos.
    private var appleOffered: Bool { Engine.available.contains(.apple) }

    /// «…¿Está abierto?. Se pegó…»: el mensaje del error a veces ya trae su signo final.
    static func problemText(_ error: String) -> String {
        let reason = error.trimmed
        let end = (reason.last.map { ".?!".contains($0) } ?? false) ? "" : "."
        return "Último problema: \(reason)\(end) Se pegó tu texto sin corregir."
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
        // Un servicio en la nube solo si ya aceptaste que tus dictados vayan a ese mismo servicio.
        let cloudHost = UserDefaults.standard.string(forKey: PrefKey.remoteCloudHost) ?? ""
        let remoteReady = RemoteLLM.config.map { !RemoteLLM.isCloud($0.baseURL) || $0.baseURL.host == cloudHost } ?? false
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
    @State private var hovering = false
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
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.muted)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Más opciones de IA").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                        // «Apple Intelligence» con espacio que no se parte: quedaba «Intelligence» sola abajo.
                        Text(Engine.available.contains(.apple)
                             ? "Compara los modelos y el espacio que ocupan, o usa tu propio modelo, un servidor o Apple\u{00A0}Intelligence"
                             : "Compara los modelos y el espacio que ocupan, o usa tu propio modelo o un servidor")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 18).padding(.vertical, 13)
                // Al pasar el mouse se nota que la tarjeta entera es un botón, como las filas del historial.
                .background(hovering ? Theme.hover : Color.clear)   // con 0,35 no se veía en oscuro
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityValue(open ? "Abierto" : "Cerrado")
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
                    Text("Comparar modelos").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text("Un modelo más grande corrige mejor, pero tarda más. Medido con 24 dictados en español; los porcentajes son frente a Medio. Para cambiar, usa «Modelo» arriba.")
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
                    Text(model.tier).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
                    if model.id == ModelStore.recommendedID { Badge(text: "Recomendado") }
                    Spacer()
                    status
                }
                Text("\(model.name) · \(model.summary)")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                // Dos líneas fijas para que las filas se alineen: arriba el acierto y la diferencia frente a Medio;
                // abajo los segundos, la memoria y el disco.
                let facts = ModelFacts.chips(for: model, base: base)
                let head = facts.filter { $0.strong || $0.tone != .plain }
                VStack(alignment: .leading, spacing: 4) {
                    if !head.isEmpty { Chips(items: head) }
                    Chips(items: facts.filter { !$0.strong && $0.tone == .plain } + [Chip(text: "\(models.sizeText(for: model)) en disco")])
                }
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
            Text("No descargado").font(.system(size: 12)).foregroundStyle(Theme.muted)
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
                out.append(Chip(text: "\(sign)\(Int(abs(rel).rounded())) % aciertos frente a Medio", tone: rel >= 0 ? .good : .bad))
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
        if let ram = ramGB(m) { out.append(Chip(text: "~\(es(ram)) GB de memoria")) }
        if out.isEmpty { out.append(Chip(text: "Sin medir")) }
        return out
    }

    /// Memoria con el modelo cargado: el archivo (sus pesos se mapean y ocupan RAM) más lo medido de Susurro.
    /// memoryGB solo no los cuenta: Medio decía 0,5 GB y en realidad son unos 5.
    static func ramGB(_ m: ModelStore.Model) -> Double? {
        m.memoryGB.map { Double(m.bytes) / 1_073_741_824 + $0 }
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
        // Sin cápsulas: cada dato se separa del siguiente con espacio.
        FlowLayout(spacing: 14, rowSpacing: 4) {
            ForEach(items, id: \.self) { chip in
                Text(chip.text)
                    .font(.system(size: 12, weight: chip.strong ? .semibold : .regular))
                    .foregroundStyle(color(chip))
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
    /// Entre una línea y la siguiente (spacing es entre fichas de la misma línea).
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + rowSpacing * CGFloat(max(0, rows.count - 1)))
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
            y += row.height + rowSpacing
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
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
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
                Text("\(ModelStore.bytesText(received)) de \(ModelStore.bytesText(total))")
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
    // Lo que ves y editas es un borrador: la IA en uso (active…) solo cambia con «Usar esta IA». Antes eran los
    // mismos ajustes, y mirar otro servicio en el selector mandaba los dictados ahí sin pulsar nada.
    @AppStorage(PrefKey.remoteDraftPreset) private var presetID = "ollama"
    @AppStorage(PrefKey.remoteDraftURL) private var url = "http://localhost:11434/v1"
    @AppStorage(PrefKey.remoteDraftModel) private var model = ""
    @AppStorage(PrefKey.remotePreset) private var activePreset = "ollama"
    @AppStorage(PrefKey.remoteURL) private var activeURL = "http://localhost:11434/v1"
    @AppStorage(PrefKey.remoteModel) private var activeModel = ""
    /// El servicio en la nube que aceptaste (uno solo): cambiar a otro vuelve a preguntar.
    @AppStorage(PrefKey.remoteCloudHost) private var cloudHost = ""
    @State private var link = ""
    @State private var linkError: String?
    @State private var resolving = false
    @State private var loadingModels = false
    @State private var showModels = false
    @State private var appleTick = 0
    @State private var key = ""
    @State private var available: [String] = []
    @State private var listError: String?
    @State private var testing = false
    @State private var testResult: (ok: Bool, text: String, seconds: Double)?
    @State private var askCloud = false
    @State private var confirmForget = false

    init(llm: LLMService, models: ModelStore) {
        RemoteLLM.seedDraft()   // antes de que se lean los campos
        _llm = ObservedObject(wrappedValue: llm)
        _models = ObservedObject(wrappedValue: models)
    }

    private var preset: RemoteLLM.Preset { RemoteLLM.presets.first { $0.id == presetID } ?? RemoteLLM.presets[0] }
    private var baseURL: URL? { RemoteLLM.normalized(url) }
    private var isCloud: Bool { baseURL.map(RemoteLLM.isCloud) ?? false }
    /// Usar una nube que aún no aceptaste pide permiso otra vez.
    private var needsConsent: Bool { isCloud && baseURL?.host != cloudHost }
    /// Lo que ves en el formulario es la IA que corrige tus dictados.
    private var showsActive: Bool {
        guard let baseURL else { return false }
        return activePreset == presetID && RemoteLLM.normalized(activeURL) == baseURL && activeModel.trimmed == model.trimmed
    }
    private var config: RemoteLLM.Config? {
        guard let baseURL, !model.trimmed.isEmpty else { return nil }
        return RemoteLLM.Config(baseURL: baseURL, model: model.trimmed, apiKey: key.isEmpty ? nil : key, presetID: presetID)
    }

    var body: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tu propia IA").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text(Engine.available.contains(.apple)
                         ? "Para ir más allá: un modelo que ya tienes, un servicio que prefieras o Apple Intelligence. Lo que elijas aquí queda como «Tu IA» en Modelo. No están medidos: si responden raro, Susurro pega tu texto sin corregir."
                         : "Para ir más allá: un modelo que ya tienes o un servicio que prefieras. Lo que elijas aquí queda como «Tu IA» en Modelo. No están medidos: si responden raro, Susurro pega tu texto sin corregir.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                Hairline()
                fileSection.padding(.horizontal, 18).padding(.vertical, 14)
                Hairline()
                serverSection.padding(.horizontal, 18).padding(.vertical, 14)
                if #available(macOS 26, *) {
                    Hairline()
                    // Se vuelve a leer al volver a la app (p. ej. después de activarla en Ajustes del Sistema).
                    appleSection.id(appleTick).padding(.horizontal, 18).padding(.vertical, 14)
                }
            }
        }
        .onAppear { key = Secrets.get(presetID) ?? "" }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in appleTick += 1 }
        .alert("Tus dictados saldrán de tu Mac", isPresented: $askCloud) {
            Button("Usar igual") { cloudHost = baseURL?.host ?? ""; activate() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Con \(baseURL?.host ?? "este servicio"), cada dictado y los resúmenes de tus reuniones se envían a ese servicio. El audio no sale: solo el texto. Lo que pase allí depende de sus términos.")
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
                Text("Modelo .gguf").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
                Text("en tu Mac, sin internet").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            if let custom = models.custom {
                let inUse = engine == Engine.local.rawValue && models.selectedID == ModelStore.customID
                HStack(spacing: 10) {
                    RadioMark(on: inUse)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(custom.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                            .lineLimit(1).truncationMode(.middle)
                        Text("\(models.sizeText(for: custom)) · \(custom.summary)").font(.system(size: 12)).foregroundStyle(Theme.muted)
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
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.green)
                        } else {
                            Button("Usar") { Task { await llm.useModel(ModelStore.customID) } }.buttonStyle(PrimaryButtonStyle())
                        }
                    case .missing:
                        // Uno bajado de Hugging Face se puede volver a bajar; tu archivo de otra carpeta, no.
                        if custom.localPath == nil, custom.url != nil {
                            Text("Falta el archivo").font(.system(size: 12)).foregroundStyle(Theme.amber)
                            redownloadCustom("Descargar otra vez")
                        } else {
                            Text("No encuentro el archivo").font(.system(size: 12)).foregroundStyle(Theme.amber)
                        }
                    case .failed(let m):
                        Text(m).font(.system(size: 12)).foregroundStyle(Theme.amber).lineLimit(2)
                        if custom.localPath == nil, custom.url != nil { redownloadCustom("Reintentar") }
                    }
                    // Mientras baja o se verifica, ahí está el Cancelar: borrar a mitad dejaba la descarga suelta.
                    if !Self.busy(models.state(for: ModelStore.customID)) {
                        Button(custom.localPath == nil ? "Borrar" : "Quitar") { confirmForget = true }.buttonStyle(SecondaryButtonStyle())
                    }
                }
                if case .downloading(let r, let t) = models.state(for: ModelStore.customID) {
                    ProgressBar(value: t > 0 ? Double(r) / Double(t) : 0)
                }
            }
            // El enlace nuevo mientras baja: tu modelo de arriba se sigue usando hasta que llegue.
            if let pending = models.pendingCustom {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle").foregroundStyle(Theme.muted)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pending.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                            .lineLimit(1).truncationMode(.middle)
                        Text("\(models.sizeText(for: pending)) · \(pending.summary)").font(.system(size: 12)).foregroundStyle(Theme.muted)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    switch models.state(for: ModelStore.pendingCustomID) {
                    case .downloading(let r, let t):
                        Text("\(Int(t > 0 ? Double(r) / Double(t) * 100 : 0)) %").font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted)
                        Button("Cancelar") { models.discardPending() }.buttonStyle(SecondaryButtonStyle())
                    case .verifying:
                        ProgressView().controlSize(.small)
                    case .failed(let m):
                        Text(m).font(.system(size: 12)).foregroundStyle(Theme.amber).lineLimit(2)
                        Button("Reintentar") {
                            models.useAfterDownload = ModelStore.pendingCustomID   // como al pulsar Descargar: al llegar, se usa
                            models.download(ModelStore.pendingCustomID)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(models.downloadingID != nil)
                        Button("Descartar") { models.discardPending() }.buttonStyle(SecondaryButtonStyle())
                    case .missing, .ready:
                        Button("Descartar") { models.discardPending() }.buttonStyle(SecondaryButtonStyle())
                    }
                }
                if case .downloading(let r, let t) = models.state(for: ModelStore.pendingCustomID) {
                    ProgressBar(value: t > 0 ? Double(r) / Double(t) : 0)
                }
            }
            HStack(spacing: 8) {
                Button { pickFile() } label: { Text("Elegir archivo…") }
                    .buttonStyle(SecondaryButtonStyle())
                    // Con un enlace en camino, al llegar reemplazaría al archivo que elijas ahora.
                    .disabled(resolving || models.downloadingID == ModelStore.pendingCustomID
                              || models.downloadingID == ModelStore.customID)
                Text("o").font(.system(size: 12)).foregroundStyle(Theme.muted)
                Field(placeholder: "Enlace de Hugging Face (huggingface.co/…)", text: $link)
                    .onSubmit { if canDownloadLink { downloadLink() } }
                Button("Descargar") { downloadLink() }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(!canDownloadLink)
            }
            if resolving {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Buscando el archivo…").font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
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
                Text("Servidor o API").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
                Text("compatible con OpenAI").font(.system(size: 12)).foregroundStyle(Theme.muted)
                Spacer()
                if let baseURL {
                    // Una IP de tu red o un nombre .local no es «tu Mac»: el texto viaja a otro equipo, sin salir a internet.
                    let here = Self.isThisMac(baseURL.host ?? "")
                    Label(isCloud ? "En la nube: tu texto sale de tu Mac" : here ? "En tu Mac: nada sale" : "En tu red: no sale a internet",
                          systemImage: isCloud ? "icloud" : "lock.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isCloud ? Theme.amber : Theme.green)
                }
            }
            HStack(spacing: 8) {
                Picker("Servicio", selection: $presetID) {
                    ForEach(RemoteLLM.presets) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().fixedSize()
                Field(placeholder: "Dirección, por ejemplo http://localhost:11434/v1", text: $url)
            }
            Text(preset.hint).font(.system(size: 12)).foregroundStyle(Theme.muted)
            HStack(spacing: 8) {
                Field(placeholder: "Modelo, por ejemplo gemma3:4b", text: $model)
                // Se consulta al hacer clic y la lista se abre cuando ya llegó (el menú se armaba antes y decía «Sin modelos»).
                Button {
                    Task {
                        loadingModels = true
                        await loadModels()
                        loadingModels = false
                        showModels = true
                    }
                } label: {
                    if loadingModels { ProgressView().controlSize(.small) } else { Text("Ver modelos") }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(loadingModels)
                .popover(isPresented: $showModels, arrowEdge: .bottom) { modelList }
            }
            if preset.needsKey || presetID == "custom" {
                HStack(spacing: 8) {
                    // Campo nativo: se adapta a claro y oscuro y muestra el anillo de foco.
                    SecureField("Clave de API (se guarda en el Llavero)", text: $key)
                        .textFieldStyle(.roundedBorder).controlSize(.large).font(.system(size: 13.5))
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
                // «En uso» solo si lo que se ve es lo que se usa y ya tiene permiso (antes cambiar a la nube no preguntaba).
                if engine == Engine.remote.rawValue, config != nil, !needsConsent, showsActive {
                    Label("En uso", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.green)
                } else {
                    Button("Usar esta IA") {
                        if needsConsent { askCloud = true } else { activate() }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(config == nil)
                }
            }
            if let r = testResult {
                Label(r.ok ? "\(ModelFacts.es(r.seconds)) s · «\(r.text)»" : r.text,
                      systemImage: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(r.ok ? Theme.green : Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: presetID) { old, new in
            // Cada servicio recuerda su dirección y su modelo: mirar otro y volver no borra lo que usabas.
            // Es el borrador: la IA en uso no cambia hasta «Usar esta IA».
            let d = UserDefaults.standard
            d.set(url, forKey: "remoteURL.\(old)")
            d.set(model, forKey: "remoteModel.\(old)")
            url = d.string(forKey: "remoteURL.\(new)") ?? (new == "custom" ? url : preset.url)
            model = d.string(forKey: "remoteModel.\(new)") ?? ""
            available = []
            testResult = nil
            key = Secrets.get(presetID) ?? ""
        }
        .onChange(of: key) { Secrets.set(key, for: presetID) }
        .onChange(of: url) { available = []; testResult = nil }
    }

    // Apple Intelligence (macOS 26): sin descargar nada, si el Mac la tiene activada.
    @available(macOS 26, *)
    @ViewBuilder private var appleSection: some View {
        HStack(spacing: 10) {
            Image(systemName: "apple.logo").foregroundStyle(Theme.muted)
            VStack(alignment: .leading, spacing: 2) {
                Text("Apple Intelligence").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
                // Por qué no está: «no activada» no sirve si aún se está bajando o si este Mac no la admite.
                Text(llm.appleProblem ?? "Incluida en macOS: no descarga nada y no sale de tu Mac")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            if engine == Engine.apple.rawValue {
                Label("En uso", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.green)
            } else if llm.appleAvailable {
                Button("Usar") { Task { await llm.setEngine(.apple) } }.buttonStyle(PrimaryButtonStyle())
            } else if appleNeedsSettings {
                Button("Abrir Ajustes del Sistema") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    /// «Abrir Ajustes del Sistema» solo ayuda cuando falta activarla.
    @available(macOS 26, *)
    private var appleNeedsSettings: Bool {
        if case .unavailable(.appleIntelligenceNotEnabled) = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// La lista de «Ver modelos» (o por qué no hay).
    @ViewBuilder private var modelList: some View {
        if available.isEmpty {
            Text(listError ?? "El servidor no tiene modelos")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 260, alignment: .leading).padding(12)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(available, id: \.self) { m in
                        Button {
                            model = m
                            showModels = false
                        } label: {
                            Text(m).font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                                .lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
            }
            .frame(width: 280, height: min(240, CGFloat(available.count) * 26 + 12))
        }
    }

    private var canDownloadLink: Bool { !link.trimmed.isEmpty && !resolving && models.downloadingID == nil }

    private static func busy(_ s: ModelStore.State) -> Bool {
        switch s {
        case .downloading, .verifying: return true
        default: return false
        }
    }

    /// localhost o 127.x: el texto no sale de este Mac. (isLocalHost también acepta tu red: IP privadas y .local.)
    private static func isThisMac(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return ["localhost", "::1", "0.0.0.0"].contains(h) || h.hasPrefix("127.")
    }

    /// Vuelve a bajar tu modelo de Hugging Face (con su enlace guardado) y lo usa al llegar.
    private func redownloadCustom(_ title: String) -> some View {
        Button(title) {
            models.useAfterDownload = ModelStore.customID
            models.download(ModelStore.customID)
        }
        .buttonStyle(SecondaryButtonStyle())
        .disabled(models.downloadingID != nil)
    }

    /// Lo que ves pasa a ser la IA en uso.
    private func activate() {
        Secrets.set(key, for: presetID)
        activePreset = presetID
        activeURL = url
        activeModel = model.trimmed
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
        guard let baseURL else { available = []; listError = "Escribe primero la dirección"; return }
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
        // Leer el enlace tarda hasta 15 s: un segundo clic dejaba la fila sin barra ni Cancelar.
        guard !resolving else { return }
        linkError = nil
        resolving = true
        let text = link
        Task {
            defer { resolving = false }
            do {
                try await models.downloadLink(text)
                link = ""
            } catch {
                linkError = error.localizedDescription
            }
        }
    }
}

/// Campo nativo: se adapta a claro y oscuro y muestra el anillo de foco.
private struct Field: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.roundedBorder).controlSize(.large).font(.system(size: 13.5))
    }
}
