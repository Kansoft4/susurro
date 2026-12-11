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
            AppModel.shared.startup()
            if !Paths.isDemo { Updater.shared.start() }   // una vez al día: ¿hay una versión nueva?
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Cmd+Q: termina la reunión en curso, descarga el modelo de IA y apaga todo antes de salir.
    /// Las ventanas se esconden al instante; si apagar tarda más de 2 s (8 s con una reunión que guardar), sale igual.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let recording = MainActor.assumeIsolated { AppModel.shared.meeting.isRecording }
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

    /// Sale ya: guarda el registro de uso y lo impreso, y se salta la limpieza final de C++
    /// (con un modelo de IA aún cargado, la de llama.cpp aborta y macOS muestra «se cerró inesperadamente»).
    static func quitNow() -> Never {
        fflush(stdout)
        Metrics.flush()
        _exit(0)
    }
}
