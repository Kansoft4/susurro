import AppKit
import SwiftUI


struct SusurroApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Susurro", id: "main") {
            RootView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 960, height: 660)
        .commands {
            CommandGroup(replacing: .appSettings) { OpenPaneButton(title: "Ajustes…", pane: .settings).keyboardShortcut(",") }
        }

        MenuBarExtra {
            MenuBarContent()
        } label: {
            MenuBarLabel()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.register()
        MainActor.assumeIsolated { Prefs.applyAppearance() }
        let args = CommandLine.arguments
        if let m = args.firstIndex(of: "--model"), m + 1 < args.count {   // pruebas: usa este .gguf
            ModelStore.overridePath = URL(fileURLWithPath: args[m + 1])
            Prefs.engineOverride = .local
        }
        if let e = args.firstIndex(of: "--engine"), e + 1 < args.count { Prefs.engineOverride = Engine(rawValue: args[e + 1]) }
        if let c = args.firstIndex(of: "--correction"), c + 1 < args.count { Prefs.correctionOverride = Correction(rawValue: args[c + 1]) }
        if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.run(file: args[i + 1])
                AppDelegate.quitNow()
            }
            return
        }
        if let i = args.firstIndex(of: "--screenshots"), i + 1 < args.count {
            // Antes de arrancar nada: sin estas dos, startup() alcanzaba a cargar tus datos reales.
            guard Paths.isDemo, ProcessInfo.processInfo.environment["SUSURRO_DATA_DIR"] != nil else {
                print("Usa SUSURRO_DATA_DIR y SUSURRO_DEMO=1: sin ellos las capturas muestran tus datos reales")
                AppDelegate.quitNow()
            }
            MainActor.assumeIsolated { AppModel.shared.startup() }
            Task { @MainActor in
                await SelfTest.screenshots(dir: args[i + 1])
                AppDelegate.quitNow()
            }
            return
        }
        if args.contains("--keychain-test") {   // guarda, lee y borra una clave de prueba en el Llavero
            let ok1 = Secrets.set("clave-de-prueba", for: "prueba-susurro")
            let read = Secrets.get("prueba-susurro")
            let ok2 = Secrets.set("", for: "prueba-susurro")
            print("guardar: \(ok1) · leer: \(read == "clave-de-prueba") · borrar: \(ok2) · queda: \(Secrets.get("prueba-susurro") == nil ? "nada" : "algo")")
            AppDelegate.quitNow()
        }
        if let i = args.firstIndex(of: "--paste-target-test") {   // qué haría al pegar en la app de enfrente, cada segundo
            let seconds = i + 1 < args.count ? Int(args[i + 1]) ?? 10 : 10
            NSApp.setActivationPolicy(.prohibited)
            Task { @MainActor in
                print("Accesibilidad: \(AXIsProcessTrusted() ? "sí" : "no")")
                for _ in 0..<seconds {
                    print(PasteTarget.describe()); fflush(stdout)
                    try? await Task.sleep(for: .seconds(1))
                }
                AppDelegate.quitNow()
            }
            return
        }
        if args.contains("--card-click-test") {   // un clic de verdad (no por Accesibilidad) sobre «Copiar»
            NSApp.setActivationPolicy(.accessory)
            Task { @MainActor in
                let card = ResultCard.shared
                card.show("Texto de prueba para la tarjeta de copiar.", pasted: false)
                try? await Task.sleep(for: .seconds(1))
                guard let p = card.debugCopyButton(), let screenHeight = NSScreen.screens.first?.frame.height else {
                    print("la tarjeta no se midió"); AppDelegate.quitNow()
                }
                let point = CGPoint(x: p.x, y: screenHeight - p.y)   // AppKit (abajo-izquierda) → CG (arriba-izquierda)
                let saved = CGEvent(source: nil)?.location
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .seconds(0.4))
                print("mouse sobre Copiar: \(card.debugHitInfo())")
                if card.debugHitInfo().contains("deja pasar clics false") {
                    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
                    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
                    try? await Task.sleep(for: .seconds(0.5))
                    print("después del clic: copiado = \(card.debugCopied)")
                } else {
                    print("no envié el clic: la tarjeta no lo recibiría")
                }
                if let saved { CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: saved, mouseButton: .left)?.post(tap: .cghidEventTap) }
                try? await Task.sleep(for: .seconds(0.3))
                AppDelegate.quitNow()
            }
            return
        }
        if args.contains("--hud-hit-test") {   // ¿la píldora deja pasar los clics a lo de debajo?
            NSApp.setActivationPolicy(.accessory)
            Task { @MainActor in
                let hud = HUD.shared
                hud.hide()
                try? await Task.sleep(for: .seconds(1))
                print("en reposo:      \(hud.debugHitInfo())")
                hud.setMeetingActive(true)
                try? await Task.sleep(for: .seconds(0.5))
                print("con reunión:    \(hud.debugHitInfo())")
                hud.setMeetingActive(false)
                hud.debugExpand(true)
                print("menú abierto:   \(hud.debugHitInfo())")
                try? await Task.sleep(for: .seconds(0.6))
                print("mouse lejos:    \(hud.debugHitInfo())")
                hud.show(.listening)
                try? await Task.sleep(for: .seconds(0.5))
                print("dictando:       \(hud.debugHitInfo())")
                hud.hide()
                ResultCard.shared.show("Texto de prueba para la tarjeta de copiar.", pasted: false)
                try? await Task.sleep(for: .seconds(1))
                print("tarjeta:        \(ResultCard.shared.debugHitInfo())")
                AppDelegate.quitNow()
            }
            return
        }
        if args.contains("--autodict-test") {
            MainActor.assumeIsolated { SelfTest.autoDictTest() }
            AppDelegate.quitNow()
        }
        if args.contains("--autodict-live-test") {
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.autoDictLiveTest()
                AppDelegate.quitNow()
            }
            return
        }
        if let i = args.firstIndex(of: "--update-test") {   // busca en un feed de prueba e instala en SUSURRO_UPDATE_TARGET
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            let feed = i + 1 < args.count ? args[i + 1] : nil
            Task { @MainActor in
                await SelfTest.updateTest(feed: feed)
                // Con SUSURRO_UPDATE_QUIT la app tiene que cerrarse sola, como al hacer clic en «Actualizar».
                if ProcessInfo.processInfo.environment["SUSURRO_UPDATE_QUIT"] == nil { AppDelegate.quitNow() }
            }
            return
        }
        if args.contains("--unload-test") {
            NSApp.setActivationPolicy(.prohibited)
            Task { @MainActor in
                await SelfTest.unloadTest()
                AppDelegate.quitNow()
            }
            return
        }
        if args.contains("--mic-latency") {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.micLatency()
                AppDelegate.quitNow()
            }
            return
        }
        if args.contains("--freno-test") {
            NSApp.setActivationPolicy(.prohibited)
            Prefs.register()
            SelfTest.frenoTest()
            AppDelegate.quitNow()
        }
        if args.contains("--cold-start") {
            NSApp.setActivationPolicy(.accessory)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.coldStart()
                AppDelegate.quitNow()
            }
            return
        }
        if let i = args.firstIndex(of: "--mic-stress") {
            let n = i + 1 < args.count ? Int(args[i + 1]) ?? 300 : 300
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.micStress(n)
                AppDelegate.quitNow()
            }
            return
        }
        if let i = args.firstIndex(of: "--hud-demo") {
            let only = i + 1 < args.count ? args[i + 1] : nil
            NSApp.setActivationPolicy(.accessory)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.hudDemo(only: only)
                AppDelegate.quitNow()
            }
            return
        }
        if let i = args.firstIndex(of: "--hf-test"), i + 1 < args.count {   // qué bajaría un enlace de Hugging Face
            Task { @MainActor in
                do {
                    let m = try await ModelStore.resolve(args[i + 1])
                    print("\(m.file) · \(m.bytes) bytes · sha256 \(m.sha256 ?? "—") · \(m.url?.absoluteString ?? "")")
                } catch { print("error: \(error.localizedDescription)") }
                AppDelegate.quitNow()
            }
            return
        }
        if let i = args.firstIndex(of: "--transcribe"), i + 1 < args.count {   // audios de una carpeta → TSV con el texto crudo
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.transcribe(folder: args[i + 1])
                AppDelegate.quitNow()
            }
            return
        }
        if let i = args.firstIndex(of: "--cleantest"), i + 1 < args.count {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.cleanText(file: args[i + 1])
                AppDelegate.quitNow()
            }
            return
        }
        if let i = args.firstIndex(of: "--summarytest"), i + 1 < args.count {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                await SelfTest.summary(file: args[i + 1])
                AppDelegate.quitNow()
            }
            return
        }
        MainActor.assumeIsolated {
            if !Paths.isDemo, let other = Self.otherInstance() {
                Task { @MainActor in await Self.settleDuplicate(other) }
            } else {
                Self.startNormally()
            }
        }
    }

    @MainActor private static func startNormally() {
        // Antes de arrancar: si se muda a Aplicaciones (esta copia se cierra), no vale la pena cargar el modelo de IA.
        if Paths.isTemporaryPlace(Bundle.main.bundlePath), !Paths.isDemo { suggestMovingToApplications() }
        AppModel.shared.startup()
        if !Paths.isDemo { Updater.shared.start() }   // una vez al día: ¿hay una versión nueva?
    }

    /// Otra Susurro abierta (otra copia: LaunchServices distingue por ruta). Las de prueba no cuentan (no son
    /// .regular) y los `Susurro --mcp` de tus IA no aparecen en esta lista.
    @MainActor private static func otherInstance() -> NSRunningApplication? {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").first {
            $0.processIdentifier != me && $0.activationPolicy == .regular && !$0.isTerminated
        }
    }

    /// Dos Susurro a la vez = cada fn dicta en las dos y el texto se pega dos veces (y dos modelos en memoria,
    /// dos historiales que se pisan). Queda una sola: la del DMG cede ante esta si esta no es temporal (la acabas
    /// de mover a Aplicaciones); en cualquier otro caso cede esta y trae al frente la que ya estaba.
    @MainActor private static func settleDuplicate(_ other: NSRunningApplication) async {
        let closing = Paths.isTemporaryPlace(other.bundleURL?.path ?? "") && !Paths.isTemporaryPlace(Bundle.main.bundlePath)
        if closing { other.terminate() }
        // Se espera a que cierre: la del DMG puede tardar unos segundos en apagarse, y la otra pudo estar ya
        // cerrándose (⌘Q y la abriste de nuevo enseguida desde otra copia).
        let deadline = Date().addingTimeInterval(closing ? 10 : 2.5)
        while !other.isTerminated, Date() < deadline { try? await Task.sleep(for: .milliseconds(200)) }
        if other.isTerminated { return startNormally() }
        if let url = other.bundleURL { NSWorkspace.shared.open(url) }   // la trae al frente y le reabre la ventana
        AppDelegate.quitNow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Abierta desde el DMG (o desde la copia temporal en la que macOS la pone): las actualizaciones y «Conecta tu
    /// IA» necesitan que viva en Aplicaciones. Si se muda, esta copia se cierra aquí mismo y la de Aplicaciones
    /// se abre sola; si no, sigue como siempre.
    @MainActor static func suggestMovingToApplications() {
        let alert = NSAlert()
        alert.messageText = "Mueve Susurro a Aplicaciones"
        alert.informativeText = "La estás abriendo fuera de la carpeta Aplicaciones. Desde ahí se actualiza sola y tus IA la encuentran siempre."
        alert.addButton(withTitle: "Mover a Aplicaciones")
        alert.addButton(withTitle: "Ahora no")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let dest = URL(fileURLWithPath: "/Applications/Susurro.app")
        let fm = FileManager.default
        let installed = Bundle(url: dest)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        // Ya hay una igual o más nueva en Aplicaciones: se abre esa en vez de cambiarla por esta.
        let keepInstalled = installed.map { !Updater.isNewer(Updater.currentVersion, than: $0) } ?? false
        var moved = keepInstalled
        if !keepInstalled {
            // La de Aplicaciones no puede estar abierta (si lo estuviera, esta habría cedido al arrancar): va a la
            // Papelera, por si acaso. Si no se pudo quitar, no se copia encima (ditto mezclaría las dos).
            if fm.fileExists(atPath: dest.path) { try? fm.trashItem(at: dest, resultingItemURL: nil) }
            if !fm.fileExists(atPath: dest.path) {
                if Updater.run("/usr/bin/ditto", [Bundle.main.bundlePath, dest.path]) == 0 {
                    // Ya la abriste una vez: la copia no vuelve a pasar por el aviso de «descargada de internet».
                    Updater.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", dest.path])
                    moved = true
                } else {
                    try? fm.removeItem(at: dest)   // lo que alcanzó a copiar (sin permiso de administrador, etc.)
                }
            }
        }
        if moved {
            // Un ayudante espera a que esta copia se cierre y abre la de Aplicaciones (así nunca hay dos a la vez).
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"",
                                String(ProcessInfo.processInfo.processIdentifier), dest.path]
            helper.standardOutput = FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            // Sin ayudante se abre ya: al arrancar, la de Aplicaciones hace cerrar a esta copia temporal.
            if (try? helper.run()) == nil { NSWorkspace.shared.open(dest) }
            quitNow()   // aún no arrancó nada (ni modelo ni micrófono): se sale ya, sin el apagado de ⌘Q
        }
        // No se pudo: que la arrastre a mano.
        let failed = NSAlert()
        failed.messageText = "No pude moverla"
        failed.informativeText = "Arrástrala tú a Aplicaciones y ábrela desde ahí."
        failed.addButton(withTitle: "Entendido")
        failed.runModal()
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
        // La copia temporal de macOS (AppTranslocation) no sirve de nada en Finder: solo se muestra la del disco.
        if !Bundle.main.bundlePath.contains("/AppTranslocation/") {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        }
    }

    /// Cmd+Q: termina la reunión en curso, descarga el modelo de IA y apaga todo antes de salir.
    /// Las ventanas se esconden al instante; si apagar tarda más de 2 s (8 s con una reunión que guardar), sale igual.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Cerrar sesión, reiniciar o apagar traen un motivo y no se detienen: solo se pregunta en un ⌘Q tuyo.
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: kAEQuitReason)
        if reason == nil, let warning = MainActor.assumeIsolated({ AppDelegate.quitWarning() }) {
            let alert = NSAlert()
            alert.messageText = warning.title
            alert.informativeText = warning.detail
            alert.addButton(withTitle: "Salir igual")
            alert.addButton(withTitle: "Cancelar")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() != .alertFirstButtonReturn { return .terminateCancel }
        }
        // 8 s también con «Terminando la transcripción…»: así alcanza a guardar la versión final.
        let recording = MainActor.assumeIsolated { AppModel.shared.meeting.isRecording || AppModel.shared.meeting.isFinishing }
        NSApp.windows.forEach { $0.orderOut(nil) }
        var replied = false
        let reply = {
            guard !replied else { return }
            replied = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task { @MainActor in
            await AppModel.shared.shutdown()
            reply()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (recording ? 8 : 2)) {
            guard !replied else { return }
            replied = true
            AppDelegate.quitNow()   // el modelo sigue descargándose: salir sin esperarlo
        }
        return .terminateLater
    }

    /// Lo que se perdería al salir ahora, para preguntar antes. nil: nada en curso (o es el actualizador el que
    /// cierra Susurro para ponerle la versión nueva).
    @MainActor static func quitWarning() -> (title: String, detail: String)? {
        if Updater.shared.relaunching { return nil }
        let app = AppModel.shared
        if app.meeting.isRecording {
            return ("Hay una reunión grabándose", "Si sales, termina ahora y se guarda sin resumen.")
        }
        // Terminar la transcripción tarda segundos y ⌘Q la espera; el resumen va aparte y puede tardar minutos.
        if !app.meeting.isFinishing, !app.meeting.summarizingIDs.isEmpty {
            return ("Susurro está haciendo el resumen de una reunión", "Si sales, la transcripción queda guardada sin resumen. Puedes rehacerlo después.")
        }
        let models = app.llm.models
        if let id = models.downloadingID, let m = models.model(for: id) {
            let pct = Int((models.progress(for: id) * 100).rounded())
            return ("Se está descargando \(m.name) (\(pct) %)", "Si sales, la descarga se cancela y la próxima vez empieza de cero.")
        }
        return nil
    }

    /// Sale ya: guarda el registro de uso y lo impreso, y se salta la limpieza final de C++
    /// (con un modelo de IA aún cargado, la de llama.cpp aborta y macOS muestra «se cerró inesperadamente»).
    static func quitNow() -> Never {
        fflush(stdout)
        Metrics.flush()
        _exit(0)
    }
}
