import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Ajustes, de lo que más se usa a lo que menos: dictado, IA, permisos, general y tus datos.
/// La IA se elige en un solo lugar (Modelo); "Más opciones de IA" sirve para comparar y para traer la tuya.
struct SettingsView: View {
    @ObservedObject var app = AppModel.shared
    @ObservedObject var llm = AppModel.shared.llm
    @ObservedObject private var nav = Navigation.shared
    @AppStorage(PrefKey.locale) private var locale = "es-US"
    @AppStorage(PrefKey.engine) private var engine = Engine.local.rawValue
    @AppStorage(PrefKey.sounds) private var sounds = true
    @AppStorage(PrefKey.correction) private var correction = Correction.light.rawValue
    @AppStorage(PrefKey.localModel) private var localModel = "medio"   // solo para saber si es Ligero (sin «Completo»)
    @AppStorage(PrefKey.appearance) private var appearance = "light"
    @AppStorage(PrefKey.idlePill) private var idlePill = true
    @AppStorage(PrefKey.pillX) private var pillX: Double?   // nil = en su lugar de siempre
    @AppStorage(PrefKey.micMode) private var micMode = "auto"
    @AppStorage(PrefKey.unloadAfter) private var unloadMinutes = 0
    @AppStorage(PrefKey.learnCorrections) private var learnCorrections = true
    @AppStorage(PrefKey.collectMetrics) private var collectMetrics = false
    @ObservedObject private var updater = Updater.shared
    @AppStorage(PrefKey.checkUpdates) private var checkUpdates = true
    @State private var metricsStatus: (dictations: Int, since: Date?) = (0, nil)
    @State private var confirmClear = false

    /// Con Ligero «Completo» no se puede: se muestra «Mínimo» sin tocar lo que guardaste.
    private var fullAllowed: Bool {
        _ = (engine, localModel)   // para que la vista se redibuje cuando cambian; la regla vive en Prefs
        return Prefs.fullCorrectionAllowed
    }
    private var shownCorrection: Binding<String> {
        Binding(get: { fullAllowed ? correction : Correction.light.rawValue },
                set: { if fullAllowed || $0 == Correction.light.rawValue { correction = $0 } })
    }

    var body: some View {
        if nav.onlyAdvanced {
            Page {
                PageHeader(title: "Más opciones de IA",
                           subtitle: Engine.available.contains(.apple)
                               ? "Compara los modelos o usa tu propio modelo, un servidor o Apple Intelligence."
                               : "Compara los modelos o usa tu propio modelo o un servidor.")
                MoreAISection(forceOpen: true)
            }
        } else {
            settings
        }
    }

    private var aiOn: Binding<Bool> {
        Binding(get: { engine != Engine.off.rawValue }, set: { on in
            let next = on ? (Engine(rawValue: UserDefaults.standard.string(forKey: PrefKey.lastEngine) ?? "") ?? .local) : .off
            Task { await llm.setEngine(Engine.available.contains(next) ? next : .local) }
        })
    }

    private var settings: some View {
        Page {
            PageHeader(title: "Ajustes")

            SettingsGroup(title: "Dictado") {
                // Mientras se descarga o falla la voz, se dice aquí (antes el detalle era fijo).
                SettingsRow(title: "Idioma", detail: app.speechReady ? "El idioma en el que vas a hablar" : app.speechStatus) {
                    Picker("Idioma", selection: $locale) {
                        ForEach(Prefs.locales, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                }
                Hairline()
                SettingsRow(title: "Micrófono",
                            detail: micMode == "auto"
                            ? "Con audífonos Bluetooth usa el del Mac: arranca al instante y tu música no baja de calidad. Ahora: \(Microphone.shared.currentName)"
                            : "Usa el micrófono elegido en Ajustes del Sistema. Ahora: \(Microphone.shared.currentName)") {
                    Picker("Micrófono", selection: $micMode) {
                        Text("Automático").tag("auto")
                        Text("El del sistema").tag("system")
                    }
                    .labelsHidden().fixedSize()
                }
                Hairline()
                SettingsRow(title: "Sonidos", detail: "Un toque suave al empezar y al terminar") {
                    Toggle("Sonidos", isOn: $sounds).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                Hairline()
                SettingsRow(title: "Píldora siempre visible",
                            detail: "Una cápsula pequeña abajo. Pasa el mouse para dictar o escuchar una reunión (⌥M). Arrástrala para moverla") {
                    HStack(spacing: 10) {
                        if pillX != nil {
                            Button("Volver a su lugar") { HUD.shared.resetPosition() }.buttonStyle(SecondaryButtonStyle())
                        }
                        Toggle("Píldora siempre visible", isOn: $idlePill).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
                Hairline()
                SettingsRow(title: "Aprender de tus correcciones",
                            detail: "Si corriges a mano una palabra recién dictada (un nombre, una marca), te la propone para el Diccionario. Relee ese campo hasta que envías el mensaje (máximo 3 minutos), sin salir de tu Mac") {
                    Toggle("Aprender de tus correcciones", isOn: $learnCorrections).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }

            SettingsGroup(title: "Corrección con IA") {
                SettingsRow(title: "Corregir con IA",
                            detail: engine == Engine.off.rawValue
                            ? "Apagada: el texto se pega tal como lo reconoce el Mac"
                            : "Quita muletillas y aplica tus autocorrecciones («a las 3, no, perdón, a las 4»)") {
                    Toggle("Corregir con IA", isOn: aiOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                if engine != Engine.off.rawValue {
                    Hairline()
                    SettingsRow(title: "Cuánto corrige", detail: !fullAllowed
                                ? "Ligero corrige solo lo mínimo, para no cambiar lo que dijiste. Para «Completo», elige Medio o Pesado en «Modelo»"
                                : correction == Correction.light.rawValue
                                ? "Mínimo: tus mismas palabras, solo limpia"
                                : "Completo: además pule, arregla palabras mal oídas y arma listas") {
                        Picker("Cuánto corrige", selection: shownCorrection) {
                            Text("Mínimo").tag(Correction.light.rawValue)
                            Text("Completo").tag(Correction.full.rawValue)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .disabled(!fullAllowed)   // el segmentado de macOS no apaga una sola opción: con Ligero queda fijo en Mínimo
                    }
                    Hairline()
                    AIPickerRow(llm: llm, models: llm.models)
                    if engine == Engine.local.rawValue {
                        Hairline()
                        SettingsRow(title: "Liberar memoria si no dictas",
                                    detail: unloadMinutes == 0
                                    ? "Nunca: la IA queda lista y el texto sale al instante. ⌘Q la libera."
                                    : "Tras \(unloadMinutes == 60 ? "1 hora" : "\(unloadMinutes) min") sin dictar sale de la memoria; vuelve a cargarse (1–3 s) al presionar fn.") {
                            Picker("Liberar memoria", selection: $unloadMinutes) {
                                Text("Nunca").tag(0)
                                Text("5 min").tag(5)
                                Text("15 min").tag(15)
                                Text("1 hora").tag(60)
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                }
            }

            if engine != Engine.off.rawValue { MoreAISection() }

            SettingsGroup(title: "Permisos") {
                PermissionRow(title: "Micrófono", detail: "Para escucharte mientras mantienes fn", ok: app.micOK) {
                    app.requestMicrophone()
                }
                Hairline()
                PermissionRow(title: "Accesibilidad", detail: "Para la tecla fn y para pegar el texto", ok: app.axOK) {
                    app.requestAccessibility()   // vuelve a poner a Susurro en la lista, igual que en Inicio
                    app.openSettings("Privacy_Accessibility")
                }
                Hairline()
                SettingsRow(title: "Audio de las llamadas", detail: "Para escuchar a los demás en reuniones. macOS lo pide la primera vez") {
                    Button("Revisar") { app.openSettings("Privacy_AudioCapture") }.buttonStyle(SecondaryButtonStyle())
                }
            }

            SettingsGroup(title: "General") {
                SettingsRow(title: "Tema", detail: "Claro por defecto") {
                    Picker("Tema", selection: $appearance) {
                        Text("Claro").tag("light")
                        Text("Oscuro").tag("dark")
                        Text("Sistema").tag("system")
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Hairline()
                SettingsRow(title: "Guía de inicio", detail: "Vuelve a ver los permisos, la voz y la IA paso a paso") {
                    // Modo repaso: se recorre libre y se cierra con Esc. No toca `onboarded`: si sales con ⌘Q a
                    // mitad, la próxima vez abres Susurro normal, no la guía de primera vez.
                    Button("Abrir") { Navigation.shared.reviewGuide = true }
                        .buttonStyle(SecondaryButtonStyle())
                }
                Hairline()
                SettingsRow(title: "Actualizaciones", detail: updateDetail) {
                    HStack(spacing: 8) {
                        if updater.state == .checking || updater.isBusyUpdating { ProgressView().controlSize(.small) }
                        if updater.latest != nil {
                            Button("Actualizar") { Task { await updater.install() } }
                                .buttonStyle(PrimaryButtonStyle()).disabled(updater.isBusyUpdating)
                        } else {
                            Button("Buscar ahora") { Task { await updater.check(notify: false) } }
                                .buttonStyle(SecondaryButtonStyle()).disabled(updater.state == .checking)
                        }
                    }
                }
                Hairline()
                SettingsRow(title: "Actualizarse sola",
                            detail: "Cada 3 horas, y al despertar el Mac, revisa si hay una versión nueva en GitHub. Si la hay, se instala cuando no estás dictando ni en una reunión y se vuelve a abrir en unos segundos. No envía nada tuyo") {
                    Toggle("Actualizarse sola", isOn: $checkUpdates).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }

            SettingsGroup(title: "Tus datos") {
                SettingsRow(title: "Carpeta de Susurro", detail: privacyText) {
                    Button("Abrir") { NSWorkspace.shared.open(Paths.support) }.buttonStyle(SecondaryButtonStyle())
                }
                Hairline()
                SettingsRow(title: "Historial de dictados",
                            detail: "\(app.history.count) \(plural(app.history.count, "dictado guardado", "dictados guardados"))") {
                    Button("Borrar") { confirmClear = true }.buttonStyle(SecondaryButtonStyle())
                        .disabled(app.history.isEmpty)
                }
                Hairline()
                SettingsRow(title: "Registro de uso para pruebas",
                            detail: "Guarda cada dictado con sus tiempos, el modelo que corrigió y si después lo corregiste a mano, más reuniones, memoria y CPU. Incluye el texto. Solo en tu Mac") {
                    Toggle("Registro de uso para pruebas", isOn: $collectMetrics).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                if collectMetrics {
                    Hairline()
                    SettingsRow(title: "Resumen de uso", detail: metricsDetail) {
                        HStack(spacing: 8) {
                            Button("Abrir carpeta") {
                                try? FileManager.default.createDirectory(at: Metrics.folder, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(Metrics.folder)
                            }
                            .buttonStyle(SecondaryButtonStyle())
                            Button("Ver resumen") { openReport() }.buttonStyle(PrimaryButtonStyle())
                                .disabled(metricsStatus.dictations == 0)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                LogoMark(size: 16)
                Text(footerText)
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
        }
        .onChange(of: locale) { Task { await AppModel.shared.prepareSpeech() } }
        .onChange(of: appearance) { Prefs.applyAppearance() }
        .onChange(of: idlePill) { HUD.shared.hide() }
        .onChange(of: micMode) { Microphone.shared.warmUp() }
        .onChange(of: unloadMinutes) { llm.unloadSettingChanged() }
        .onChange(of: collectMetrics) { if collectMetrics { Metrics.log("metrics_on") } }
        // También con cada dictado nuevo: el conteo se actualiza si dictas con Ajustes abierto.
        .task(id: "\(collectMetrics) \(app.history.first?.id.uuidString ?? "")") {
            // Leer el registro entero puede tardar: fuera del hilo principal.
            let s = await Task.detached(priority: .utility) { Metrics.status() }.value
            if !Task.isCancelled { metricsStatus = s }   // un cambio más nuevo del interruptor manda
        }
        .confirmationDialog("¿Borrar todo el historial de dictados?", isPresented: $confirmClear) {
            Button("Borrar historial", role: .destructive) { app.clearHistory() }
            // El registro de uso para pruebas guarda el texto de cada dictado: si no, quedaría ahí.
            if FileManager.default.fileExists(atPath: Metrics.folder.path) {
                Button("Borrar también el registro de uso", role: .destructive) {
                    app.clearHistory()
                    Metrics.erase()   // en la cola del registro: una escritura pendiente no vuelve a crear la carpeta
                    metricsStatus = (0, nil)
                }
            }
        } message: {
            Text("No se puede deshacer. Tus estadísticas (solo números) se quedan.")
        }
    }

    private var updateDetail: String {
        if updater.waitingToInstall { return "Se actualiza apenas termine la reunión" }
        let version = Updater.currentVersion
        switch updater.state {
        case .checking: return "Buscando…"
        case .downloading(let p): return "Descargando Susurro \(updater.latest?.version ?? "")… \(Int((p * 100).rounded())) %"
        case .installing: return "Instalando… Susurro se cierra y se vuelve a abrir sola"
        case .failed(let message): return message
        case .available: return "Susurro \(updater.latest?.version ?? "") está lista (tienes la \(version)). Un clic: se descarga, se instala y se vuelve a abrir"
        case .upToDate, .idle:
            guard let last = updater.lastCheck else { return "Tienes la \(version)" }
            let when = Calendar.current.isDateInToday(last) ? "hoy" : { let f = RelativeDateTimeFormatter(); f.locale = Locale(identifier: "es"); return f.localizedString(for: last, relativeTo: Date()) }()
            // En .idle el dato es de una revisión anterior: no se promete que sea la más nueva.
            if updater.state == .upToDate { return "Tienes la \(version), la más nueva (revisado \(when))" }
            return "Tienes la \(version) · revisado \(when)"
        }
    }

    private var metricsDetail: String {
        guard metricsStatus.dictations > 0, let since = metricsStatus.since else {
            return "Aún no hay dictados registrados. Úsalo una semana y vuelve aquí (o pídele a tu IA «revisa cómo me fue con Susurro»)"
        }
        let df = DateFormatter(); df.locale = Locale(identifier: "es"); df.dateFormat = "d 'de' MMMM"
        let n = metricsStatus.dictations
        return "\(n) \(plural(n, "dictado", "dictados")) desde el \(df.string(from: since)). También puedes pedirle a tu IA «revisa cómo me fue con Susurro»"
    }

    /// Escribe el resumen de los últimos 7 días en la carpeta del registro y lo abre.
    private func openReport() {
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy-MM-dd"
        let url = Metrics.folder.appending(path: "Resumen \(df.string(from: Date())).md")
        try? FileManager.default.createDirectory(at: Metrics.folder, withIntermediateDirectories: true)
        try? Metrics.report(days: 7).write(to: url, atomically: true, encoding: .utf8)
        if let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Si la corrección usa un servicio en la nube, se dice claro en vez de prometer "100 % local".
    private var cloudHost: String? {
        guard engine == Engine.remote.rawValue, let c = RemoteLLM.config, RemoteLLM.isCloud(c.baseURL) else { return nil }
        return c.baseURL.host
    }

    private var privacyText: String {
        if let host = cloudHost { return "Reuniones e historial se guardan en este Mac. Para corregir, el texto se envía a \(host)" }
        return "Reuniones e historial. Nunca salen de este Mac"
    }

    private var footerText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.5"
        if let host = cloudHost { return "Susurro \(version) · La corrección usa \(host), en la nube · ⌘Q libera toda la memoria" }
        return "Susurro \(version) · Dictado 100 % local · ⌘Q libera toda la memoria"
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: title)
            Card(padding: 0) { VStack(spacing: 0) { content } }
        }
    }
}

struct SettingsRow<Accessory: View>: View {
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
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.green)
            } else {
                Button("Permitir", action: action).buttonStyle(PrimaryButtonStyle())
            }
        }
    }
}
