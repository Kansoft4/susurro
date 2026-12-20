import AppKit
import AVFoundation
import SwiftUI

// MARK: - La guía de inicio, en cuatro pasos
//
// Una ventana compacta. A la izquierda, un panel oscuro con un título corto y un solo botón. A la derecha, un
// paisaje a sangre con el arte ASCII de la web y, encima, un rectángulo pequeño que responde de verdad: las barras
// se mueven cuando hablas, la tecla se ilumina cuando presionas fn, la IA que eliges muestra su descarga y tu primer
// dictado cae ahí mismo. La primera vez no se avanza sin lo necesario para dictar (micrófono, Accesibilidad y la
// voz). La IA y la prueba no encierran a nadie. Abierta desde Ajustes es un repaso: se recorre libre y se cierra
// con Esc.

/// Los colores de la web: la guía es siempre oscura, aunque la app esté en claro.
enum Guia {
    static let size = CGSize(width: 820, height: 540)
    static let turba = Color(hex: 0x1B211D)
    static let panel = Color(hex: 0x1C221E)
    static let lino = Color(hex: 0xF3EFE2)
    static let parrafo = Color(hex: 0xD7DACB)
    static let tenue = Color(hex: 0xA9B1A6)
    static let brote = Color(hex: 0xC1DBAD)      // «listo», la tecla iluminada, las barras
    static let miel = Color(hex: 0xFFDB96)       // avisos
    static let caja = Color(hex: 0x1E2521)       // el rectángulo sobre el paisaje

    /// El paisaje de un paso (Resources/Paisajes), leído una vez.
    @MainActor static func photo(_ name: String) -> NSImage? {
        if let cached = photos[name] { return cached }
        guard let url = Bundle.main.resourceURL?.appending(path: "Paisajes/\(name).webp"),
              let image = NSImage(contentsOf: url) else { return nil }
        photos[name] = image
        return image
    }
    @MainActor private static var photos: [String: NSImage] = [:]
}

enum GuideStep: Int, CaseIterable, Identifiable {
    case microphone, key, ai, tryIt
    var id: Int { rawValue }

    var name: String {
        switch self {
        case .microphone: return "Micrófono"
        case .key: return "Tecla fn"
        case .ai: return "IA"   // «Tu IA» en Ajustes es otra cosa (tu propio modelo o servidor)
        case .tryIt: return "Pruébalo"
        }
    }
    var photo: String {
        switch self {
        case .microphone: return "microfono"
        case .key: return "tecla"
        case .ai: return "ia"
        case .tryIt: return "prueba"
        }
    }
    var motif: AsciiMotif {
        switch self {
        case .microphone: return .flow    // las palabras corren alrededor de las barras: tu voz
        case .key: return .star           // la estrella de Susurro en cuadritos: se enciende con fn
        case .ai: return .bloom          // flores de puntos que se abren mientras baja la IA
        case .tryIt: return .burst       // un destello que estalla con tu primer dictado
        }
    }
}

/// Las IA que se pueden elegir en la guía.
enum GuideAI: Hashable {
    case model(String)   // ligero, medio, pesado (o el modelo que ya tenías)
    case apple
    case off
}

struct OnboardingView: View {
    @ObservedObject var app = AppModel.shared
    @ObservedObject var models = AppModel.shared.llm.models
    @ObservedObject private var nav = Navigation.shared
    @AppStorage(PrefKey.onboarded) private var onboarded = false
    @AppStorage(PrefKey.guideAIDecided) private var aiDecided = false
    @AppStorage(PrefKey.guideTried) private var tried = false
    @AppStorage(PrefKey.engine) private var engineRaw = Engine.local.rawValue
    @AppStorage(PrefKey.locale) private var locale = "es-US"
    @AppStorage(PrefKey.correction) private var correction = Correction.light.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var index = 0
    /// Hasta dónde llegaste: el camino de arriba deja volver, nunca adelantarse.
    @State private var furthest = 0
    @State private var started = Date()
    @State private var askedAccessibility = false
    @State private var accessibilityAskedAt: Date?
    @State private var fnDown = false
    @State private var fnSeen = false
    @State private var tryText = ""
    @State private var tryBaseline: UUID??
    @State private var tryResult: HistoryItem?
    @State private var boxZone: CGRect = .zero
    @State private var arrivals: [GuideStep: Int] = [:]
    @StateObject private var meter = MicMeter()
    @FocusState private var tryFocused: Bool
    private let fastPoll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private let steps = GuideStep.allCases
    private var review: Bool { nav.reviewGuide && onboarded }
    private var step: GuideStep { steps.indices.contains(index) ? steps[index] : .microphone }
    private var finished: Bool { step == .tryIt && tryResult != nil }
    private var engine: Engine { Engine(rawValue: engineRaw) ?? .local }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                topChrome
                HStack(spacing: 0) {
                    leftPanel.frame(width: max(400, geo.size.width * 0.5))
                    scenery.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(Guia.panel)
        .background(GuideWindowSize())
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .onAppear(perform: setUp)
        .onDisappear(perform: leaveStep)
        .onReceive(fastPoll) { _ in pollWhileWaiting() }
        .onChange(of: app.micOK) { _, ok in
            if ok && step == .microphone { confirm("Micrófono permitido"); meter.start() }
        }
        .onChange(of: app.axOK && app.keysActive) { _, ok in
            if ok && step == .key {
                NSApp.activate(ignoringOtherApps: true)   // estabas en Ajustes del Sistema: la guía vuelve al frente
                confirm("Accesibilidad permitida. Presiona fn para probar.")
                arrive(.key)
            }
        }
        .onChange(of: app.speechReady) { _, ok in if ok && step == .ai { confirm("Voz lista") } }
        .onChange(of: models.isReady) { _, ready in if ready { confirm("IA lista") } }
        .onChange(of: app.history.first?.id) { _, _ in checkTry() }
        .onChange(of: nav.onboardingStep) { _, _ in setUp() }
        .onChange(of: locale) { Task { await AppModel.shared.prepareSpeech() } }
    }

    // MARK: Arriba: el camino y la barra de progreso

    private var topChrome: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack(spacing: 12) {
                    ForEach(steps) { s in
                        if s.rawValue > 0 {
                            Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Guia.tenue.opacity(0.45))
                        }
                        Button { if s.rawValue <= furthest || review { go(to: s.rawValue) } } label: {
                            Text(s.name)
                                .font(.system(size: 12, weight: s == step ? .semibold : .medium))
                                .foregroundStyle(s == step ? Guia.lino : s.rawValue < index ? Guia.parrafo : Guia.tenue.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .disabled(!(s.rawValue <= furthest || review))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Paso \(index + 1) de \(steps.count): \(step.name)")
                HStack {
                    Spacer()
                    if review {
                        Button("Cerrar guía") { closeReview() }
                            .buttonStyle(GuideTextButtonStyle())
                            .keyboardShortcut(.cancelAction)
                            .padding(.trailing, 18)
                    }
                }
            }
            .frame(height: 38)
            .background(Guia.panel)
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.08))
                    Rectangle().fill(Guia.lino.opacity(0.85)).frame(width: bar.size.width * progress)
                }
            }
            .frame(height: 2)
            .animation(.easeInOut(duration: 0.5), value: progress)
            .accessibilityHidden(true)
        }
    }

    private var progress: CGFloat {
        (CGFloat(index) + (finished || isComplete(step) ? 1 : 0.5)) / CGFloat(steps.count)
    }

    // MARK: Izquierda: Atrás, título, una frase y los botones

    private var leftPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if index > 0 {
                    Button { go(to: index - 1) } label: { Label("Atrás", systemImage: "arrow.left") }
                        .buttonStyle(GuideTextButtonStyle())
                        .keyboardShortcut("[", modifiers: .command)
                }
            }
            .frame(height: 26)
            Spacer(minLength: 10)
            // Si no cabe (Apple Intelligence suma una opción más en el paso de la IA), se desplaza en vez de cortarse.
            ViewThatFits(in: .vertical) {
                leftText
                ScrollView(.vertical) { leftText.padding(.trailing, 6) }.scrollIndicators(.automatic)
            }
            .id("texto-\(index)-\(finished)")
            .transition(reduceMotion ? .opacity
                        : .asymmetric(insertion: .opacity.combined(with: .offset(y: 12)), removal: .opacity))
            Spacer(minLength: 10)
            buttons
        }
        .padding(.horizontal, 36)
        .padding(.top, 16)
        .padding(.bottom, 26)
        .background(Guia.panel)
    }

    private var leftText: some View {
        VStack(alignment: .leading, spacing: 12) {
            title.accessibilityAddTraits(.isHeader)
            Text(lead)
                .font(.system(size: 14)).foregroundStyle(Guia.parrafo).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            detail.padding(.top, 4)
        }
    }

    /// Título en dos tonos, como Typeless: el arranque en gris y la palabra clave en blanco, todo en SF.
    private var title: some View {
        let parts: [(String, Bool)] = {
            switch step {
            case .microphone: return [("Habla para probar tu ", false), ("micrófono", true)]
            case .key: return [("Presiona ", false), ("fn", true), (" para probar tu atajo", false)]
            case .ai: return [("Elige tu ", false), ("IA", true)]
            case .tryIt: return finished ? [("Así de ", false), ("fácil", true)] : [("Dicta ", false), ("este mensaje", true)]
            }
        }()
        return parts.reduce(Text("")) { text, part in
            text + Text(part.0).foregroundStyle(part.1 ? Guia.lino : Guia.tenue)
        }
        .font(.system(size: 27, weight: .bold))
        .kerning(-0.4)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var lead: String {
        switch step {
        case .microphone:
            return "Susurro solo escucha mientras mantienes fn. El audio se queda en tu Mac."
        case .key:
            return app.axOK
                ? "Mantén fn para dictar en cualquier app; al soltarla, el texto se pega donde está el cursor."
                : "Para notar fn y pegar donde escribes, Susurro necesita Accesibilidad. Nunca lee contraseñas."
        case .ai:
            return "Limpia lo que dictas sin internet: pone puntos, quita los «eh» y entiende cuando te corriges."
        case .tryIt:
            return finished
                ? "Hablaste como hablas y quedó escrito bien. Toca fn dos veces para dictar con las manos libres; ⌥M escucha una reunión."
                : "Haz clic en el recuadro, mantén fn, lee en voz alta y suelta."
        }
    }

    @ViewBuilder private var detail: some View {
        switch step {
        case .microphone:
            if app.micOK {
                Question(text: "¿Ves las barras moverse cuando hablas?")
            } else if app.micRestricted {
                StatusLine(kind: .warning, text: "Quien administra este Mac bloqueó el micrófono (un perfil o Tiempo en pantalla). Pídele que lo permita; aquí lo notamos solos.")
            } else if app.micDenied {
                StatusLine(kind: .warning, text: "macOS lo tiene bloqueado. Actívalo en Ajustes del Sistema › Privacidad y seguridad › Micrófono; aquí lo notamos solos.")
            }
        case .key:
            if app.axOK && app.keysActive {
                Question(text: "¿Ves la tecla iluminarse cuando la presionas?")
                if app.fnKeyAction != 0 && !Paths.isDemo {
                    HStack(spacing: 8) {
                        StatusLine(kind: .hint, text: "Para que 🌐 no abra los emojis: «No hacer nada».")
                        Button("Abrir Teclado") { app.openKeyboardSettings() }.buttonStyle(GuideTextButtonStyle())
                    }
                }
                if app.wisprRunning && !Paths.isDemo {
                    HStack(spacing: 8) {
                        StatusLine(kind: .warning, text: "Wispr Flow también usa fn.")
                        Button("Cerrar Wispr Flow") { app.quitWispr() }.buttonStyle(GuideTextButtonStyle())
                    }
                }
            } else if app.axOK {
                StatusLine(kind: .warning, text: "El permiso está, pero fn aún no responde. Pulsa Reintentar.")
            } else if askedAccessibility {
                StatusLine(kind: .working, text: "En la lista, activa Susurro. Aquí lo notamos solos.")
                if let at = accessibilityAskedAt, Date().timeIntervalSince(at) > 20 {
                    StatusLine(kind: .hint, text: "¿Ya está activado y no lo notamos? Quítalo con −, agrégalo de nuevo con + y actívalo.")
                    Button("Mostrar Susurro en el Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                    .buttonStyle(GuideTextButtonStyle())
                }
            }
        case .ai:
            aiChoices
        case .tryIt:
            if !finished { Quote(text: Self.phrase) }
        }
    }

    static let phrase = "Hola Andrés, eh, te confirmo que nos vemos el jueves, no perdón, el viernes a las tres."

    // MARK: Elegir la IA

    private var currentAI: GuideAI {
        switch engine {
        case .local: return .model(models.selectedID)
        case .apple: return .apple
        case .off: return .off
        case .remote: return .model("")   // tu servidor: se elige en Ajustes, aquí no se marca ninguna
        }
    }

    /// Con 8 GB o menos, Ligero; si no, Medio (la misma que marca Ajustes).
    private var recommendedID: String { ModelStore.recommendedID }

    private var aiChoices: some View {
        VStack(spacing: 6) {
            ForEach(models.visibleCatalog.filter { ["ligero", "medio", "pesado"].contains($0.id) || $0.id == models.selectedID },
                    id: \.id) { m in
                ChoiceRow(selected: currentAI == .model(m.id),
                          title: m.tier,
                          detail: models.state(for: m.id) == .ready ? "descargada" : (m.bytes > 0 ? ModelStore.bytesText(m.bytes) : nil),
                          subtitle: subtitle(for: m),
                          badge: m.id == recommendedID ? "Recomendada" : nil) { choose(.model(m.id)) }
            }
            if AppModel.shared.llm.appleAvailable {
                ChoiceRow(selected: currentAI == .apple, title: "Apple Intelligence", detail: nil,
                          subtitle: "Viene con macOS, no descarga nada", badge: nil) { choose(.apple) }
            }
            ChoiceRow(selected: currentAI == .off, title: "Sin IA", detail: nil,
                      subtitle: "Solo quita los «eh», sin pulir", badge: nil) { choose(.off) }
            if !app.speechReady, app.speechFix != nil {
                StatusLine(kind: .warning, text: app.speechStatus).padding(.top, 4)
            } else if engine == .local, case .failed(let message) = models.state {
                StatusLine(kind: .warning, text: message).padding(.top, 4)
            } else {
                StatusLine(kind: aiAdvice.warning ? .warning : .hint, text: aiAdvice.text).padding(.top, 4)
            }
        }
    }

    /// Cuál elegir, con la memoria de este Mac: la recomendación, o un aviso si la elegida le queda grande.
    private var aiAdvice: (text: String, warning: Bool) {
        let ram = ModelStore.macRAMGB
        if engine == .local, let m = models.model(for: models.selectedID), ram < m.minRAMGB {
            return ("\(m.tier) pide \(m.minRAMGB) GB de memoria y tu Mac tiene \(ram): irá lenta. Mejor \(tierName(recommendedID)).", true)
        }
        return ("Tu Mac tiene \(ram) GB de memoria: te recomendamos \(tierName(recommendedID)). La cambias cuando quieras en Ajustes.", false)
    }

    private func tierName(_ id: String) -> String { models.model(for: id)?.tier ?? id.capitalized }

    /// Para quién es cada una, en palabras de todos los días (los números van en el rectángulo de la derecha).
    private func subtitle(for m: ModelStore.Model) -> String {
        switch m.id {
        case "ligero": return "La más rápida; corrige lo mínimo"
        case "medio": return "Acierta casi siempre, al instante"
        case "pesado": return "La más precisa, pero más lenta"
        default: return "La que ya tenías"
        }
    }

    private func choose(_ choice: GuideAI) {
        guard choice != currentAI else { return }
        switch choice {
        case .model(let id): Task { await app.llm.useModel(id) }
        case .apple: Task { await app.llm.setEngine(.apple) }
        case .off: Task { await app.llm.setEngine(.off) }
        }
    }

    // MARK: Botones

    private var buttons: some View {
        HStack(spacing: 10) {
            Spacer()
            if let secondary {
                Button(secondary.label, action: secondary.action).buttonStyle(GuideSecondaryButtonStyle())
            }
            Button(action: primary.action) {
                HStack(spacing: 7) {
                    if primary.working { ProgressView().controlSize(.small).tint(Guia.turba) }
                    Text(primary.label)
                }
            }
            .buttonStyle(GuidePrimaryButtonStyle())
            .disabled(!primary.enabled)
            .keyboardShortcut(.defaultAction)
        }
        .frame(minHeight: 40)
    }

    // MARK: Derecha: el paisaje, el arte ASCII y el rectángulo vivo

    private var scenery: some View {
        ZStack {
            if let image = Guia.photo(step.photo) {
                // La foto llena sin mandar en el tamaño (con scaledToFill sola, una foto ancha agrandaba la vista).
                Color.clear
                    .overlay { Image(nsImage: image).resizable().interpolation(.high).scaledToFill() }
                    .clipped()
                    .id("foto-\(index)-\(finished)")
                    .transition(.opacity)
            }
            LinearGradient(colors: [Color.black.opacity(0.22), Color.black.opacity(0.05), Color.black.opacity(0.25)],
                           startPoint: .top, endPoint: .bottom)
            AsciiArt(motif: step.motif, avoid: boxZone == .zero ? [] : [boxZone],
                     progress: downloadFraction, trigger: arrivals[step] ?? 0,
                     level: step == .key ? (fnDown ? 1 : 0) : Double(meter.level),
                     onLight: step == .tryIt, running: true)   // el cielo de esa foto es claro: tinta oscura
                .id("arte-\(index)")
                .transition(.opacity)
            if step == .microphone {
                // Golondrinas de puntos que vuelan alrededor de las barras.
                AsciiArt(motif: .swallows, avoid: boxZone == .zero ? [] : [boxZone], onLight: false, running: true)
                    .id("golondrinas-\(index)")
                    .transition(.opacity)
            }
            box
                .background(GeometryReader { geo in
                    Color.clear.preference(key: BoxZoneKey.self, value: geo.frame(in: .named("paisaje")).insetBy(dx: -10, dy: -10))
                })
                .padding(26)
                // En el paso de fn, la estrella va arriba y el rectángulo abajo.
                .frame(maxHeight: .infinity, alignment: step == .key ? .bottom : .center)
                .padding(.bottom, step == .key ? 18 : 0)
        }
        .coordinateSpace(name: "paisaje")
        .onPreferenceChange(BoxZoneKey.self) { boxZone = $0 }
        .clipped()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var box: some View {
        switch step {
        case .microphone: MicBox(levels: meter.levels, active: app.micOK, device: app.micOK ? Microphone.shared.currentName : nil)
        case .key: KeyBox(down: fnDown, seen: fnSeen, ready: app.axOK && app.keysActive)
        case .ai: SetupBox(models: models, engine: engine, voiceReady: app.speechReady, locale: $locale,
                           correction: $correction, appleName: "Apple Intelligence")
        case .tryIt: TryBox(text: $tryText, result: tryResult, focused: $tryFocused,
                            aiNote: engine == .local && !models.isReady ? aiNote : nil)
        }
    }

    private var aiNote: String {
        if case .downloading = models.state { return "La IA sigue descargándose (\(Int(downloadFraction * 100)) %): por ahora sale sin pulir." }
        return "Sin la IA, el texto sale con una limpieza básica."
    }

    // MARK: Qué hace cada botón

    private struct Action {
        var label: String
        var enabled = true
        var working = false
        var action: () -> Void
    }

    private var primary: Action {
        let next = Action(label: "Sí, continuar") { advance() }
        if review {
            if step == .tryIt { return Action(label: "Cerrar guía") { closeReview() } }
            if isComplete(step) { return Action(label: "Continuar") { advance() } }
        }
        switch step {
        case .microphone:
            if app.micOK { return next }
            if app.micRestricted { return Action(label: "Micrófono bloqueado", enabled: false) {} }
            if app.micDenied { return Action(label: "Abrir Ajustes del Sistema") { app.openSettings("Privacy_Microphone") } }
            return Action(label: "Continuar") { app.requestMicrophone() }
        case .key:
            if app.axOK && app.keysActive { return next }
            if app.axOK { return Action(label: "Reintentar") { app.startKeysIfPossible() } }
            return Action(label: askedAccessibility ? "Abrir Ajustes del Sistema" : "Continuar") {
                if !askedAccessibility { app.requestAccessibility() }
                app.openSettings("Privacy_Accessibility")
                askedAccessibility = true
                accessibilityAskedAt = Date()
            }
        case .ai:
            if !app.speechReady {
                switch app.speechFix {
                case .permission: return Action(label: app.speechNeedsSettings ? "Abrir Ajustes del Sistema" : "Permitir la voz") { app.fixSpeech() }
                case .dictation: return Action(label: "Abrir Teclado") { app.fixSpeech() }
                case .retry: return Action(label: "Reintentar") { app.fixSpeech() }
                case nil: return Action(label: "Preparando la voz", enabled: false, working: true) {}
                }
            }
            guard engine == .local else { return Action(label: "Continuar") { aiDecided = true; advance() } }
            switch models.state {
            case .ready, .downloading, .verifying: return Action(label: "Continuar") { aiDecided = true; advance() }
            case .failed: return Action(label: "Reintentar") { aiDecided = true; models.download() }
            case .missing:
                if models.otherDownload != nil { return Action(label: "Continuar") { aiDecided = true; advance() } }
                return Action(label: "Descargar · \(models.sizeText)") { aiDecided = true; models.download() }
            }
        case .tryIt:
            return Action(label: "Terminar", enabled: finished || tried) { finish() }
        }
    }

    private var secondary: Action? {
        if review {
            return isComplete(step) || step == .tryIt ? nil : Action(label: "Saltar") { advance() }
        }
        switch step {
        case .microphone where app.micOK:
            return Action(label: "No, cambiar micrófono") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input") {
                    NSWorkspace.shared.open(url)
                }
            }
        case .key where app.axOK && app.keysActive:
            return Action(label: "Mi teclado no tiene fn") { advance() }
        case .ai where app.speechReady && engine == .local && models.state == .missing && models.otherDownload == nil:
            return Action(label: "Ahora no") { aiDecided = true; advance() }
        case .tryIt where !finished:
            return Action(label: "Lo pruebo después") { tried = true; finish() }
        default:
            return nil
        }
    }

    // MARK: Navegación

    private func setUp() {
        if let shot = nav.onboardingStep {
            index = min(max(0, shot), steps.count - 1)
            furthest = index
            if step == .key { fnSeen = true; fnDown = true }
            arrivals[step] = 1
            return
        }
        started = Date()
        // Retoma en el primer paso que falta, leyendo los permisos de verdad (cambian fuera de la app).
        index = review ? 0 : (steps.firstIndex { !isComplete($0) } ?? steps.count - 1)
        furthest = review ? steps.count - 1 : index
        enter(step)
    }

    private func isComplete(_ s: GuideStep) -> Bool {
        switch s {
        case .microphone: return app.micOK
        case .key: return app.axOK && app.keysActive
        case .ai:
            guard app.speechReady else { return false }
            return engine != .local || aiDecided || models.isReady || models.isDownloadingSelected
        case .tryIt: return tried
        }
    }

    private func advance() {
        Metrics.log("guide_step", ["step": step.name, "seconds": Int(Date().timeIntervalSince(started))])
        go(to: index + 1)
    }

    private func go(to target: Int) {
        guard steps.indices.contains(target) else { return }
        leaveStep()
        withAnimation(reduceMotion ? .easeInOut(duration: 0.25) : .timingCurve(0.16, 1, 0.3, 1, duration: 0.8)) {
            index = target
            furthest = max(furthest, target)
        }
        enter(steps[target])
    }

    /// Al entrar a un paso: lo que hace falta para su rectángulo vivo.
    private func enter(_ s: GuideStep) {
        guard nav.onboardingStep == nil else { return }
        switch s {
        case .microphone:
            if app.micOK { meter.start() }
        case .key:
            fnSeen = false
            app.dictation.keyProbe = { event in
                switch event {
                case .fnDown: fnDown = true; fnSeen = true; return true
                case .fnUp: fnDown = false; return true
                default: return false
                }
            }
            if app.axOK && app.keysActive { arrive(.key) }
        case .ai:
            // Con 8 GB, Ligero de entrada; si ya tenías otra IA (o un modelo descargado), se respeta. Solo la
            // primera vez: si ya elegiste una (aunque no la hayas descargado) y vuelves con «Atrás», se queda la tuya.
            let neverChose = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[PrefKey.localModel] == nil
            if !review, neverChose, engine == .local, !aiDecided, models.state(for: models.selectedID) != .ready,
               models.selectedID != recommendedID, ["ligero", "medio", "pesado"].contains(models.selectedID) {
                Task { await app.llm.useModel(recommendedID) }
            }
        case .tryIt:
            tryBaseline = .some(app.history.first?.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { tryFocused = true }   // el pegado cae aquí
        }
    }

    /// Al salir de un paso: soltar el micrófono y devolverle fn al dictado.
    private func leaveStep() {
        meter.stop()
        app.dictation.keyProbe = nil
        fnDown = false
    }

    private func arrive(_ s: GuideStep) { arrivals[s, default: 0] += 1 }

    private func confirm(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    /// Mientras esperas un permiso se revisa cada segundo (el sondeo normal es cada 2 s).
    private func pollWhileWaiting() {
        guard step == .microphone || step == .key, nav.onboardingStep == nil else { return }
        app.refreshSystemState()
        if step == .key { app.startKeysIfPossible() }
    }

    private func checkTry() {
        guard step == .tryIt, let baseline = tryBaseline, let newest = app.history.first,
              newest.id != baseline, tryResult == nil else { return }
        withAnimation(.easeInOut(duration: 0.6)) { tryResult = newest }
        tried = true
        arrive(.tryIt)
        confirm("Primer dictado listo")
        Metrics.log("guide_first_dictation", ["seconds": Int(Date().timeIntervalSince(started))])
    }

    private func finish() {
        Metrics.log("guide_done", ["seconds": Int(Date().timeIntervalSince(started))])
        leaveStep()
        onboarded = true
        nav.reviewGuide = false
        nav.pane = .home
    }

    private func closeReview() {
        leaveStep()
        nav.reviewGuide = false
        if !onboarded { onboarded = true }
    }

    private var downloadFraction: Double {
        switch models.state {
        case .ready: return 1
        case .verifying: return 0.97
        case .downloading(let received, let total): return total > 0 ? Double(received) / Double(total) : 0
        default: return 0.08
        }
    }
}

private struct BoxZoneKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

extension ModelStore {
    /// El modelo elegido se está bajando o verificando.
    var isDownloadingSelected: Bool {
        switch state {
        case .downloading, .verifying: return true
        default: return false
        }
    }
}

/// La guía va en una ventana compacta: al aparecer encoge la ventana (y no deja agrandarla); al irse, la devuelve
/// a como estaba.
/// Invisible para el mouse: sin esto, esta vista (detrás de toda la guía) se tragaba los clics y «Continuar»
/// solo funcionaba con el teclado o VoiceOver.
private final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct GuideWindowSize: NSViewRepresentable {
    final class Coordinator {
        weak var window: NSWindow?
        var previous: NSSize?
        var wasResizable = true
        var quitObserver: NSObjectProtocol?
        deinit { if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughView()
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            guard let window = view.window, coordinator.window == nil else { return }
            coordinator.window = window
            coordinator.previous = window.frame.size
            coordinator.wasResizable = window.styleMask.contains(.resizable)
            window.styleMask.remove(.resizable)
            // La barra de título va oculta: el marco de la ventana es todo el contenido (setContentSize dejaba
            // una franja negra abajo, del alto de la barra).
            window.setFrame(NSRect(origin: window.frame.origin, size: Guia.size), display: true)
            window.center()
            // ⌘Q con la guía abierta: macOS guardaba el tamaño chico y la app volvía a abrir apretada.
            coordinator.quitObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak coordinator] _ in
                MainActor.assumeIsolated {
                    guard let coordinator, let window = coordinator.window else { return }
                    window.orderOut(nil)   // que no se vea crecer al cerrar
                    GuideWindowSize.restore(coordinator)
                    if !window.frameAutosaveName.isEmpty { window.saveFrame(usingName: window.frameAutosaveName) }
                }
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let observer = coordinator.quitObserver { NotificationCenter.default.removeObserver(observer) }
        coordinator.quitObserver = nil
        restore(coordinator)
    }

    /// Devuelve la ventana a su tamaño de antes (al menos 960 × 660), redimensionable otra vez.
    static func restore(_ coordinator: Coordinator) {
        guard let window = coordinator.window else { return }
        if coordinator.wasResizable { window.styleMask.insert(.resizable) }
        let before = coordinator.previous ?? NSSize(width: 960, height: 660)
        let size = NSSize(width: max(960, before.width), height: max(660, before.height))
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
        window.center()
    }
}

// MARK: - El micrófono de la guía: el nivel de tu voz, solo mientras estás en ese paso

@MainActor
final class MicMeter: ObservableObject {
    @Published private(set) var levels = [CGFloat](repeating: 0, count: 15)
    @Published private(set) var level: CGFloat = 0
    private var id: UUID?
    private var lastPush = Date.distantPast

    func start() {
        guard id == nil, AppModel.shared.micOK, !Navigation.shared.snapshotMode else { return }
        id = try? Microphone.shared.subscribe { buffer in
            guard let data = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            guard n > 0 else { return }
            var sum: Float = 0
            for i in 0..<n { sum += data[i] * data[i] }
            let rms = sqrt(sum / Float(n))
            DispatchQueue.main.async {
                MainActor.assumeIsolated { AppModel.shared.guideMeter?.push(rms) }
            }
        }
        AppModel.shared.guideMeter = self
    }

    func stop() {
        if let id { Microphone.shared.unsubscribe(id) }   // el punto naranja se apaga al salir del paso
        id = nil
        if AppModel.shared.guideMeter === self { AppModel.shared.guideMeter = nil }
        levels = levels.map { _ in 0 }
        level = 0
    }

    fileprivate func push(_ rms: Float) {
        let now = Date()
        guard now.timeIntervalSince(lastPush) > 1.0 / 24 else { return }
        lastPush = now
        let value = CGFloat(min(1, sqrt(max(0, rms)) * 3.2))
        level = level * 0.5 + value * 0.5
        levels.removeFirst()
        levels.append(level)
    }
}

// MARK: - Los rectángulos vivos

/// El rectángulo oscuro sobre el paisaje.
private struct LiveBox<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Guia.caja.opacity(0.92)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
            .shadow(color: .black.opacity(0.35), radius: 22, y: 10)
    }
}

private struct MicBox: View {
    let levels: [CGFloat]
    let active: Bool
    let device: String?

    var body: some View {
        LiveBox {
            VStack(spacing: 12) {
                HStack(alignment: .center, spacing: 6) {
                    ForEach(levels.indices, id: \.self) { i in
                        let v = active ? levels[i] : 0
                        Capsule()
                            .fill(v > 0.06 ? Guia.brote : Color.white.opacity(0.22))
                            .frame(width: 7, height: 14 + 40 * v)
                    }
                }
                .frame(height: 56)
                .animation(.easeOut(duration: 0.08), value: levels)
                Text(device ?? "Esperando el permiso del micrófono")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Guia.tenue)
                    .lineLimit(1)
            }
            .frame(width: 240)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(active ? "Nivel del micrófono" : "Micrófono sin permiso")
    }
}

private struct KeyBox: View {
    let down: Bool
    let seen: Bool
    let ready: Bool

    var body: some View {
        LiveBox {
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(down ? Guia.brote : Color.white.opacity(0.05))
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(down ? Guia.brote : Color.white.opacity(ready ? 0.75 : 0.25), lineWidth: 2)
                    VStack(alignment: .leading, spacing: 0) {
                        Image(systemName: "globe").font(.system(size: 11, weight: .medium))
                        Spacer()
                        Text("fn").font(.system(size: 20, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(down ? Guia.turba : Guia.lino.opacity(ready ? 1 : 0.4))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 68, height: 68)
                .scaleEffect(down ? 0.95 : 1)
                .animation(.easeOut(duration: 0.1), value: down)
                Text(!ready ? "Falta el permiso de Accesibilidad" : seen ? "¡Ahí está!" : "Presiona fn")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(seen && ready ? Guia.brote : Guia.tenue)
            }
            .frame(width: 200)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(seen ? "Tecla fn detectada" : "Tecla fn")
    }
}

/// La tarjeta de ajustes: el idioma de tu voz, la IA que elegiste (con su descarga) y cuánto corrige.
private struct SetupBox: View {
    @ObservedObject var models: ModelStore
    let engine: Engine
    let voiceReady: Bool
    @Binding var locale: String
    @Binding var correction: String
    let appleName: String

    var body: some View {
        LiveBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 9) {
                    Image(systemName: "waveform").font(.system(size: 12, weight: .semibold)).foregroundStyle(Guia.brote)
                        .frame(width: 16)
                    Text("Voz").font(.system(size: 13, weight: .semibold)).foregroundStyle(Guia.lino)
                    Spacer(minLength: 6)
                    Picker("Idioma", selection: $locale) {
                        ForEach(Prefs.locales, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize().controlSize(.small)
                    if voiceReady {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Guia.brote).font(.system(size: 13))
                    } else {
                        ProgressView().controlSize(.small).tint(Guia.tenue)
                    }
                }
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 9) {
                        Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(Guia.brote)
                            .frame(width: 16)
                        Text(aiName).font(.system(size: 13, weight: .semibold)).foregroundStyle(Guia.lino).lineLimit(1)
                        Spacer(minLength: 6)
                        if aiReady {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Guia.brote).font(.system(size: 13))
                        }
                        Text(aiStatus).font(.system(size: 11.5)).foregroundStyle(aiReady ? Guia.brote : Guia.tenue)
                            .monospacedDigit().lineLimit(1)
                    }
                    if let aiFraction {
                        HStack(spacing: 8) {
                            GuideBar(value: aiFraction)
                            Button("Cancelar") { models.cancel() }.buttonStyle(GuideTextButtonStyle())
                        }
                    }
                    if let facts {
                        Text(facts).font(.system(size: 11)).foregroundStyle(Guia.tenue).monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if engine != .off {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                    HStack(spacing: 9) {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Guia.brote).frame(width: 16)
                        Text("Corrige").font(.system(size: 13, weight: .semibold)).foregroundStyle(Guia.lino)
                        Spacer(minLength: 6)
                        GuideSegmented(label: "Cuánto corrige", selection: shownCorrection, options: [
                            .init(title: "Mínimo", tag: Correction.light.rawValue),
                            .init(title: "Completo", tag: Correction.full.rawValue, enabled: fullAllowed,
                                  help: "Con Ligero no: elige Medio o Pesado"),
                        ])
                    }
                    Text(!fullAllowed
                         ? "Ligero corrige solo lo mínimo, para no cambiar lo que dijiste. Para «Completo», elige Medio o Pesado."
                         : correction == Correction.light.rawValue
                         ? "Tus mismas palabras, con puntos y sin los «eh»."
                         : "Además pule, arregla palabras mal oídas y arma listas.")
                        .font(.system(size: 11)).foregroundStyle(Guia.tenue)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 300)
        }
    }

    /// Con Ligero «Completo» no se puede: se ve «Lo mínimo» y lo que guardaste vuelve con Medio o Pesado.
    private var fullAllowed: Bool {
        _ = (engine, models.selectedID)   // para redibujar al cambiar; la regla vive en Prefs
        return Prefs.fullCorrectionAllowed
    }
    private var shownCorrection: Binding<String> {
        Binding(get: { fullAllowed ? correction : Correction.light.rawValue },
                set: { if fullAllowed || $0 == Correction.light.rawValue { correction = $0 } })
    }

    /// Lo medido con los dictados de prueba: aciertos, tiempo y memoria de la IA elegida.
    private var facts: String? {
        guard engine == .local, let acc = models.model.accuracy, let sec = models.model.seconds else { return nil }
        var parts = ["Acertó \(Int((acc * 24).rounded())) de 24 dictados de prueba", "\(ModelFacts.es(sec)) s por dictado"]
        if let ram = ModelFacts.ramGB(models.model) { parts.append("unos \(Int(ram.rounded())) GB de memoria") }
        return parts.joined(separator: " · ")
    }

    private var aiName: String {
        switch engine {
        case .local: return "IA · \(models.model.tier)"
        case .apple: return appleName
        case .off: return "Sin IA"
        case .remote: return "Tu propia IA"
        }
    }

    private var aiReady: Bool {
        switch engine {
        case .local: return models.isReady
        default: return true
        }
    }

    private var aiStatus: String {
        guard engine == .local else { return engine == .off ? "Limpieza básica" : "Lista" }
        switch models.state {
        case .ready: return "Lista"
        case .verifying: return "Verificando…"
        case .downloading(let r, let t): return "\(ModelStore.bytesText(r)) de \(ModelStore.bytesText(t))"
        case .failed: return "No se pudo descargar"
        case .missing: return models.otherDownload != nil ? "Bajando otra IA…" : "Sin descargar · \(models.sizeText)"
        }
    }

    private var aiFraction: Double? {
        guard engine == .local else { return nil }
        if case .downloading(let r, let t) = models.state, t > 0 { return Double(r) / Double(t) }
        return nil
    }
}

private struct TryBox: View {
    @Binding var text: String
    let result: HistoryItem?
    var focused: FocusState<Bool>.Binding
    let aiNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach([Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)], id: \.self) { c in
                    Circle().fill(c).frame(width: 9, height: 9)
                }
                Spacer()
                Text("Notas").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Guia.tenue)
                Spacer()
                Color.clear.frame(width: 39, height: 1)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Guia.lino)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .focused(focused)
                    .accessibilityLabel("Pruébalo: dicta aquí")
                if text.isEmpty {
                    Text("Haz clic aquí, mantén fn y lee el mensaje…")
                        .font(.system(size: 13)).foregroundStyle(Guia.tenue.opacity(0.6))
                        .padding(.horizontal, 15).padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 130)
            if let result, !result.raw.isEmpty, result.raw != result.text {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                Text("Dijiste: «\(result.raw)»")
                    .font(.system(size: 11)).italic().foregroundStyle(Guia.tenue.opacity(0.85))
                    .lineLimit(3)
                    .padding(.horizontal, 12).padding(.vertical, 9)
            } else if let aiNote {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                Text(aiNote).font(.system(size: 11)).foregroundStyle(Guia.tenue)
                    .padding(.horizontal, 12).padding(.vertical, 9)
            }
        }
        .frame(width: 310)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Guia.caja.opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.35), radius: 22, y: 10)
    }
}

// MARK: - Piezas de la guía

private struct ChoiceRow: View {
    let selected: Bool
    let title: String
    let detail: String?
    let subtitle: String
    let badge: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                ZStack {
                    Circle().strokeBorder(selected ? Guia.brote : Color.white.opacity(0.3), lineWidth: 1.5)
                    if selected { Circle().fill(Guia.brote).padding(4) }
                }
                .frame(width: 16, height: 16)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Guia.lino)
                        if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(Guia.tenue) }
                    }
                    .lineLimit(1)
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Guia.tenue).lineLimit(1)
                }
                Spacer(minLength: 6)
                if let badge {
                    Text(badge).font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Guia.brote)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.white.opacity(0.07) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Guia.brote.opacity(0.45) : Color.white.opacity(0.09)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct Question: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(Guia.lino)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct Quote: View {
    let text: String
    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Guia.brote.opacity(0.5)).frame(width: 2)
            Text(text).font(.system(size: 16, weight: .semibold)).italic().foregroundStyle(Guia.lino)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)   // la raya mide lo que el texto, no toda la columna
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Lee en voz alta: \(text)")
    }
}

private struct StatusLine: View {
    enum Kind { case done, working, warning, hint }
    let kind: Kind
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            switch kind {
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Guia.brote)
            case .working:
                ProgressView().controlSize(.small).tint(Guia.tenue).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            case .warning:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Guia.miel)
            case .hint:
                Image(systemName: "info.circle").foregroundStyle(Guia.tenue)
            }
            Text(text)
                .font(.system(size: 12.5, weight: kind == .done ? .semibold : .regular))
                .foregroundStyle(kind == .done ? Guia.brote : kind == .warning ? Guia.miel : Guia.tenue)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12.5))
        .accessibilityElement(children: .combine)
    }
}

/// Selector de dos o tres opciones con la que no se puede apagada a la vista (el segmentado de macOS
/// no atenúa una sola opción).
private struct GuideSegmented: View {
    struct Option { var title: String; var tag: String; var enabled = true; var help: String? = nil }
    let label: String
    @Binding var selection: String
    let options: [Option]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.tag) { option in
                let on = option.tag == selection
                Button { if option.enabled { selection = option.tag } } label: {
                    Text(option.title)
                        .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Guia.turba : option.enabled ? Guia.lino : Guia.tenue.opacity(0.45))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(on ? Guia.brote : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!option.enabled)
                .help(option.enabled ? "" : (option.help ?? ""))
                .accessibilityAddTraits(on ? [.isSelected] : [])
                .accessibilityHint(option.enabled ? "" : (option.help ?? ""))
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

private struct GuideBar: View {
    let value: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule().fill(Guia.brote).frame(width: max(6, geo.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 5)
        .animation(.easeOut(duration: 0.25), value: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progreso de la descarga")
        .accessibilityValue("\(Int((min(1, max(0, value)) * 100).rounded())) %")
    }
}

/// El botón principal: cápsula clara con letras oscuras.
struct GuidePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { StyledLabel(configuration: configuration) }

    private struct StyledLabel: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Guia.turba)
                .padding(.horizontal, 18)
                .frame(minHeight: 36)
                .background(Capsule(style: .circular).fill(configuration.isPressed ? Color(hex: 0xE2DCC8) : Guia.lino))
                .opacity(enabled ? 1 : 0.4)
                .offset(y: configuration.isPressed ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

/// El otro camino («No, cambiar micrófono», «Ahora no»): cápsula con borde.
struct GuideSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Guia.lino.opacity(configuration.isPressed ? 0.7 : 0.92))
            .padding(.horizontal, 16)
            .frame(minHeight: 36)
            .background(Capsule(style: .circular).fill(Color.white.opacity(configuration.isPressed ? 0.08 : 0.03)))
            .overlay(Capsule(style: .circular).strokeBorder(Color.white.opacity(0.16)))
    }
}

/// Enlaces discretos: «Atrás», «Cerrar guía», «Cancelar».
struct GuideTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Guia.tenue.opacity(configuration.isPressed ? 0.6 : 1))
            .padding(.vertical, 5)
            .contentShape(Rectangle())
    }
}
