import AppKit
import SwiftUI

/// Primera vez: permisos, voz, IA en un clic y una prueba. Todo en una pantalla.
struct OnboardingView: View {
    @ObservedObject var app = AppModel.shared
    @ObservedObject var models = AppModel.shared.llm.models
    @AppStorage(PrefKey.onboarded) private var onboarded = false
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue
    @State private var tryText = ""

    @ObservedObject private var nav = Navigation.shared

    var body: some View {
        Group {
            if nav.snapshotMode {
                GeometryReader { geo in
                    column.fixedSize(horizontal: false, vertical: true).frame(width: geo.size.width)
                }
                .clipped()
            } else {
                ScrollView { column }
            }
        }
        .background(Theme.bg)
    }

    private var column: some View {
        VStack(spacing: 26) {
            VStack(spacing: 12) {
                LogoMark(size: 58)
                Text("Te damos la bienvenida a Susurro").font(Theme.serif(34)).foregroundStyle(Theme.ink)
                HStack(spacing: 6) {
                    Text("Mantén")
                    KeyCap(label: "fn")
                    Text("y habla en cualquier app. Todo se procesa en tu Mac.")
                }
                .font(.system(size: 14)).foregroundStyle(Theme.muted)
                Text("¿Tu teclado no tiene fn? Haz clic en la píldora de abajo para dictar.")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
            .padding(.top, 8)

            VStack(spacing: 10) {
                Step(number: 1, title: "Micrófono", detail: "Para escucharte mientras mantienes fn.", done: app.micOK) {
                    Button("Permitir") { app.requestMicrophone() }.buttonStyle(PrimaryButtonStyle())
                }
                Step(number: 2, title: "Accesibilidad",
                     detail: "Para la tecla fn y para pegar el texto. En la lista, activa «Susurro».", done: app.axOK) {
                    Button("Abrir Accesibilidad") {
                        app.requestAccessibility()
                        app.openSettings("Privacy_Accessibility")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                Step(number: 3, title: "Reconocimiento de voz", detail: app.speechStatus, done: app.speechReady) {
                    switch app.speechFix {
                    case .retry:
                        Button("Reintentar") { app.fixSpeech() }.buttonStyle(PrimaryButtonStyle())
                    case .permission:
                        Button("Permitir") { app.fixSpeech() }.buttonStyle(PrimaryButtonStyle())
                    case .dictation:
                        Button("Abrir Teclado") { app.fixSpeech() }.buttonStyle(PrimaryButtonStyle())
                    case nil:
                        ProgressView().controlSize(.small)
                    }
                }
                if engine == Engine.local.rawValue {
                    AIStep(models: models)
                }
                if app.fnKeyAction != 0 && !Paths.isDemo {
                    Step(number: nil, title: "Tecla 🌐 (recomendado)",
                         detail: "En «Presionar la tecla 🌐 para», elige «No hacer nada»: así fn no abre los emojis.", done: false) {
                        Button("Abrir Teclado") { app.openKeyboardSettings() }.buttonStyle(SecondaryButtonStyle())
                    }
                }
                if app.wisprRunning && !Paths.isDemo {
                    Step(number: nil, title: "Wispr Flow está abierto",
                         detail: "También usa la tecla fn. Ciérralo para que no choquen.", done: false) {
                        Button("Cerrar Wispr Flow") { app.quitWispr() }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            }

            TryIt(text: $tryText, enabled: app.micOK && app.axOK)

            VStack(spacing: 10) {
                Button {
                    onboarded = true
                    Navigation.shared.pane = .home
                } label: {
                    Text("Empezar a usar Susurro").frame(minWidth: 220)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!(app.micOK && app.axOK))
                Text(app.micOK && app.axOK
                     ? "Puedes volver a esta guía desde Ajustes."
                     : "Primero da los permisos de micrófono y accesibilidad.")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
        }
        .padding(.horizontal, 40).padding(.top, 56).padding(.bottom, 40)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }
}

private struct Step<Action: View>: View {
    let number: Int?
    let title: String
    let detail: String
    let done: Bool
    @ViewBuilder var action: Action

    var body: some View {
        Card(padding: 16) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(done ? Theme.green.opacity(0.15) : Theme.hover)
                    if done {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.green)
                    } else if let number {
                        Text("\(number)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    } else {
                        Image(systemName: "lightbulb").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.amber)
                    }
                }
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)   // VoiceOver leía «1» o «checkmark» sueltos
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text(detail).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)   // título y detalle de una vez; el botón queda aparte
                Spacer(minLength: 12)
                if done {
                    Text("Listo").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.green)
                } else {
                    action
                }
            }
        }
    }
}

private struct AIStep: View {
    @ObservedObject var models: ModelStore

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    ZStack {
                        Circle().fill(models.isReady ? Theme.green.opacity(0.15) : Theme.hover)
                        if models.isReady {
                            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.green)
                        } else {
                            Text("4").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("IA para corregir").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                        Text(models.isReady
                             ? "\(models.model.name) listo en tu Mac. Funciona sin internet."
                             : "Quita muletillas y aplica tus autocorrecciones. Un clic: \(models.model.name), \(models.sizeText), una sola vez.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 12)
                    if models.isReady {
                        Text("Listo").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.green)
                    }
                }
                if !models.isReady {
                    ModelProgress(models: models).padding(.leading, 44)
                }
            }
        }
    }
}

/// Un lugar para probar el dictado sin salir de la bienvenida.
private struct TryIt: View {
    @Binding var text: String
    let enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Pruébalo")
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .accessibilityLabel("Pruébalo: dicta aquí")
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .frame(height: 96)
                    .disabled(!enabled)
                if text.isEmpty {
                    Text(enabled ? "Haz clic aquí, mantén fn y di algo como: «Hola, eh, esto es una prueba de Susurro»."
                                 : "Cuando des los permisos, podrás probar aquí.")
                        .font(.system(size: 13.5)).foregroundStyle(Theme.faint)
                        .padding(.horizontal, 17).padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
    }
}
