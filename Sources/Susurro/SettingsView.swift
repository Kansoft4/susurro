import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var app = AppModel.shared
    @ObservedObject var llm = AppModel.shared.llm
    @AppStorage(PrefKey.locale) private var locale = "es-US"
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue
    @AppStorage(PrefKey.sounds) private var sounds = true
    @AppStorage(PrefKey.correction) private var correction = Correction.light.rawValue
    @AppStorage(PrefKey.appearance) private var appearance = "dark"
    @AppStorage(PrefKey.idlePill) private var idlePill = true
    @AppStorage(PrefKey.micMode) private var micMode = "auto"
    @State private var confirmClear = false

    var body: some View {
        Page {
            PageHeader(title: "Ajustes")

            SettingsGroup(title: "Apariencia") {
                SettingsRow(title: "Tema", detail: "Oscuro por defecto") {
                    Picker("", selection: $appearance) {
                        Text("Oscuro").tag("dark")
                        Text("Claro").tag("light")
                        Text("Sistema").tag("system")
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }

            SettingsGroup(title: "Dictado") {
                SettingsRow(title: "Idioma", detail: "El idioma en el que vas a hablar") {
                    Picker("", selection: $locale) {
                        ForEach(Prefs.locales, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                }
                Hairline()
                SettingsRow(title: "Micrófono",
                            detail: micMode == "auto"
                            ? "Con audífonos Bluetooth usa el del Mac: arranca al instante y tu música no baja de calidad. Ahora: \(Microphone.shared.currentName)"
                            : "Usa el micrófono elegido en Ajustes del Sistema. Ahora: \(Microphone.shared.currentName)") {
                    Picker("", selection: $micMode) {
                        Text("Automático").tag("auto")
                        Text("El del sistema").tag("system")
                    }
                    .labelsHidden().fixedSize()
                }
                Hairline()
                SettingsRow(title: "Sonidos", detail: "Un toque suave al empezar y al terminar") {
                    Toggle("", isOn: $sounds).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                Hairline()
                SettingsRow(title: "Píldora siempre visible",
                            detail: "Una cápsula pequeña abajo. Pasa el mouse para dictar o escuchar una reunión (⌥M)") {
                    Toggle("", isOn: $idlePill).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }

            SettingsGroup(title: "Corrección con IA") {
                SettingsRow(title: "Nivel", detail: correction == Correction.light.rawValue
                            ? "Tus mismas palabras: quita muletillas y aplica autocorrecciones"
                            : "Además pule, arregla palabras mal oídas y arma listas") {
                    Picker("", selection: $correction) {
                        Text("Ligera").tag(Correction.light.rawValue)
                        Text("Completa").tag(Correction.full.rawValue)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Hairline()
                SettingsRow(title: "Motor", detail: llm.statusText) {
                    Picker("", selection: $engine) {
                        ForEach(Engine.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .labelsHidden().fixedSize()
                }
                if engine == Engine.local.rawValue {
                    Hairline()
                    ModelRow(models: llm.models)
                }
            }

            SettingsGroup(title: "Permisos") {
                PermissionRow(title: "Micrófono", detail: "Para escucharte mientras mantienes fn", ok: app.micOK) {
                    app.requestMicrophone()
                }
                Hairline()
                PermissionRow(title: "Accesibilidad", detail: "Para la tecla fn y para pegar el texto", ok: app.axOK) {
                    app.openSettings("Privacy_Accessibility")
                }
                Hairline()
                SettingsRow(title: "Audio del sistema", detail: "Se pide la primera vez que escuchas una reunión") {
                    Button("Revisar") { app.openSettings("Privacy_AudioCapture") }.buttonStyle(SecondaryButtonStyle())
                }
            }

            SettingsGroup(title: "Tus datos") {
                SettingsRow(title: "Carpeta de Susurro", detail: "Reuniones e historial. Nunca salen de este Mac") {
                    Button("Abrir") { NSWorkspace.shared.open(Paths.support) }.buttonStyle(SecondaryButtonStyle())
                }
                Hairline()
                SettingsRow(title: "Guía de inicio", detail: "Permisos, voz e IA paso a paso") {
                    Button("Abrir") { UserDefaults.standard.set(false, forKey: PrefKey.onboarded) }
                        .buttonStyle(SecondaryButtonStyle())
                }
                Hairline()
                SettingsRow(title: "Historial de dictados", detail: "\(app.history.count) dictados guardados") {
                    Button("Borrar") { confirmClear = true }.buttonStyle(SecondaryButtonStyle())
                        .disabled(app.history.isEmpty)
                }
            }

            HStack(spacing: 8) {
                LogoMark(size: 16)
                Text("Susurro 1.3 · Dictado 100 % local · ⌘Q libera toda la memoria")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            }
        }
        .onChange(of: engine) { Task { await llm.reload() } }
        .onChange(of: correction) { Task { await llm.reload() } }
        .onChange(of: locale) { Task { await AppModel.shared.prepareSpeech() } }
        .onChange(of: appearance) { Prefs.applyAppearance() }
        .onChange(of: idlePill) { HUD.shared.hide() }
        .onChange(of: micMode) { Microphone.shared.warmUp() }
        .confirmationDialog("¿Borrar todo el historial de dictados?", isPresented: $confirmClear) {
            Button("Borrar historial", role: .destructive) { app.clearHistory() }
        }
    }

}

private struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: title)
            Card(padding: 0) { VStack(spacing: 0) { content } }
        }
    }
}

private struct SettingsRow<Accessory: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                if let detail {
                    Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let ok: Bool
    let action: () -> Void

    var body: some View {
        SettingsRow(title: title, detail: detail) {
            if ok {
                Label("Permitido", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.green)
            } else {
                Button("Permitir", action: action).buttonStyle(PrimaryButtonStyle())
            }
        }
    }
}
