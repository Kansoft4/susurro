import SwiftUI

/// Tarjeta "IA en un clic": descargar, ver el progreso, cancelar o reintentar.
struct AISetupCard: View {
    @ObservedObject var models: ModelStore
    var compact = false

    var body: some View {
        Card(padding: compact ? 16 : 20) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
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
                    .font(.system(size: 12)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                Button { Task { await AppModel.shared.llm.useModel(ModelStore.defaultID) } } label: {
                    Text("Usar Medio")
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
                Text("Descargar y configurar · \(models.sizeText)")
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
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.green)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(.system(size: 12)).foregroundStyle(Theme.amber)
                Button { models.download() } label: { Text("Reintentar") }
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

/// La barra de progreso nativa de macOS en el verde de acento. VoiceOver ya lee el porcentaje solo.
struct ProgressBar: View {
    let value: Double

    var body: some View {
        ProgressView(value: min(1, max(0, value)))
            .progressViewStyle(.linear)
            .tint(Theme.accent)
            .accessibilityLabel("Progreso de la descarga")
    }
}
