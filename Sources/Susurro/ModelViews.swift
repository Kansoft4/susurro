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
                        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.brand)
                        Image(systemName: "sparkles").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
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
        models.isReady ? "IA lista en tu Mac" : "IA para corregir tus dictados"
    }

    private var subtitle: String {
        if models.isReady {
            return "\(models.model.name) quita muletillas y aplica tus autocorrecciones. Funciona sin internet."
        }
        return "Un clic y Susurro descarga y configura \(models.model.name) (\(models.sizeText), una sola vez). Después funciona sin internet y nada sale de tu Mac."
    }
}

/// Botón, barra de progreso y estado de la descarga del modelo.
struct ModelProgress: View {
    @ObservedObject var models: ModelStore

    var body: some View {
        switch models.state {
        case .missing:
            Button { models.download() } label: {
                Label("Descargar y configurar · \(models.sizeText)", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
        case .downloading(let received, let total):
            VStack(alignment: .leading, spacing: 8) {
                ProgressBar(value: total > 0 ? Double(received) / Double(total) : 0)
                HStack {
                    Text("Descargando… \(Int((total > 0 ? Double(received) / Double(total) : 0) * 100)) %")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                    Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) de \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted).monospacedDigit()
                    Spacer()
                    Button("Cancelar") { models.cancel() }.buttonStyle(SecondaryButtonStyle())
                }
            }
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
    }
}

/// Fila del modelo en Ajustes.
struct ModelRow: View {
    @ObservedObject var models: ModelStore
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Modelo").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                    Text("\(models.model.name) · \(models.sizeText) · el mejor en las pruebas para corregir en español")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if models.isReady {
                    Button("Borrar") { confirmDelete = true }.buttonStyle(SecondaryButtonStyle())
                }
            }
            if !models.isReady { ModelProgress(models: models) }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .confirmationDialog("¿Borrar el modelo de IA? Libera \(models.sizeText); puedes volver a descargarlo.",
                            isPresented: $confirmDelete) {
            Button("Borrar modelo", role: .destructive) {
                Task {
                    await AppModel.shared.llm.shutdown()
                    models.delete()
                    await AppModel.shared.llm.startup()
                }
            }
        }
    }
}
