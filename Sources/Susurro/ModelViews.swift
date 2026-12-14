import SwiftUI

/// Tarjeta "IA en un clic": descargar, ver el progreso, cancelar o reintentar.
struct AISetupCard: View {
    @ObservedObject var models: ModelStore
    var compact = false

    var body: some View {
        Card(padding: compact ? 16 : 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.buttonFill)
                        Image(systemName: "sparkles").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.onButton)
                    }
                    .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.ink)
                        Text(subtitle).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                ModelProgress(models: models)
            }
        }
    }

    private var title: String {
        if models.isReady { return "IA lista en tu Mac" }
        if models.model.url == nil { return "No encuentro tu modelo" }
        return "IA para corregir tus dictados"
    }

    private var subtitle: String {
        if models.isReady {
            return "\(models.model.name) quita muletillas y aplica tus autocorrecciones. Funciona sin internet."
        }
        // Tu .gguf de otra carpeta: no hay nada que descargar (el botón no hacía nada).
        if models.model.url == nil {
            return "Elígelo otra vez en Ajustes › Más opciones de IA, o vuelve a Medio."
        }
        if let other = models.otherDownload {
            let name = ModelStore.shortName(other)
            return models.useAfterDownload == other.id
                ? "Se está descargando \(name). Cuando termine, Susurro lo configura."
                : "Se está descargando \(name). Cuando termine, podrás descargar \(models.model.name)."
        }
        return "Un clic y Susurro descarga y configura \(models.model.name) (\(models.sizeText), una sola vez). Después funciona sin internet y nada sale de tu Mac."
    }
}

/// Botón, barra de progreso y estado de la descarga del modelo.
struct ModelProgress: View {
    @ObservedObject var models: ModelStore

    var body: some View {
        if models.model.url == nil, models.state == .missing {
            // Tu archivo .gguf ya no está donde estaba: no se puede descargar, solo elegir otro o volver a Medio.
            VStack(alignment: .leading, spacing: 8) {
                Text("No encuentro \(models.model.file). ¿Lo moviste o desconectaste el disco?")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                Button { Task { await AppModel.shared.llm.useModel(ModelStore.defaultID) } } label: {
                    Label("Usar Medio", systemImage: "arrow.uturn.backward.circle.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        } else if let other = models.otherDownload {
            // Solo hay una descarga a la vez: se muestra la que va (con su Cancelar) en vez de un botón que no hace nada.
            switch models.state(for: other.id) {
            case .downloading(let received, let total):
                bar(received, total, "Descargando \(ModelStore.shortName(other))…")
            default:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Verificando \(ModelStore.shortName(other))…").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                }
            }
        } else {
            own
        }
    }

    @ViewBuilder private var own: some View {
        switch models.state {
        case .missing:
            Button { models.download() } label: {
                Label("Descargar y configurar · \(models.sizeText)", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
        case .downloading(let received, let total):
            bar(received, total, "Descargando…")
        case .verifying:
            VStack(alignment: .leading, spacing: 8) {
                ProgressBar(value: 1)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Verificando y configurando…").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                }
            }
        case .ready:
            Label("Lista", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.green)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(.system(size: 12.5)).foregroundStyle(Theme.amber)
                Button { models.download() } label: { Label("Reintentar", systemImage: "arrow.clockwise") }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(models.downloadingID != nil && models.downloadingID != models.selectedID)
            }
        }
    }

    private func bar(_ received: Int64, _ total: Int64, _ what: String) -> some View {
        let fraction = total > 0 ? Double(received) / Double(total) : 0
        return VStack(alignment: .leading, spacing: 8) {
            ProgressBar(value: fraction)
            HStack {
                Text("\(what) \(Int(fraction * 100)) %")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                Text("\(ModelStore.bytesText(received)) de \(ModelStore.bytesText(total))")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).monospacedDigit()
                Spacer()
                Button("Cancelar") { models.cancel() }.buttonStyle(SecondaryButtonStyle())
            }
        }
    }
}

struct ProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule().fill(Theme.brand).frame(width: max(8, geo.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 7)
        .animation(.easeOut(duration: 0.25), value: value)
        // Son dos formas dibujadas: sin esto, VoiceOver no dice nada de la descarga.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progreso de la descarga")
        .accessibilityValue("\(Int((min(1, max(0, value)) * 100).rounded())) %")
    }
}
