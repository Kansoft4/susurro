import AppKit
import AVFoundation

/// Pega el texto donde esté el cursor (Cmd+V simulado) y luego devuelve tu portapapeles como estaba.
enum Paster {
    /// Marca de los eventos de teclado que manda Susurro (FnKeyMonitor los deja pasar sin mirarlos).
    static let marker: Int64 = 0x5355_5355
    /// Tu portapapeles de antes, mientras espera a devolverse. Si llega otro dictado en ese rato se
    /// reutiliza (antes el segundo guardaba el primer dictado y tu portapapeles se perdía), siempre que
    /// el portapapeles siga teniendo el dictado (`ours`): si copiaste algo entretanto, eso es lo que se guarda.
    nonisolated(unsafe) private static var pending: (saved: [NSPasteboardItem], ours: Int, restore: DispatchWorkItem)?
    /// Lo que puede tardar una app en leer el portapapeles tras el ⌘V: apps lentas (Office, escritorios
    /// remotos) lo leen tarde. Hasta entonces el portapapeles no se devuelve ni se pega otro dictado encima.
    static let readWindow: TimeInterval = 1.5

    static func paste(_ text: String) {
        let pb = NSPasteboard.general
        let saved: [NSPasteboardItem]
        pending?.restore.cancel()
        if let pending, pb.changeCount == pending.ours {
            saved = pending.saved
        } else {
            saved = (pb.pasteboardItems ?? []).map { item in
                let copy = NSPasteboardItem()
                for type in item.types {
                    if let data = item.data(forType: type) { copy.setData(data, forType: type) }
                }
                return copy
            }
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        // Los gestores de portapapeles ignoran este tipo: el dictado no ensucia tu historial.
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let ours = pb.changeCount

        sendCommandV()

        // Antes de readWindow, apps lentas leían el ⌘V tarde y pegaban tu portapapeles viejo.
        let restore = DispatchWorkItem {
            pending = nil
            guard pb.changeCount == ours else { return }
            pb.clearContents()
            if !saved.isEmpty { pb.writeObjects(saved) }
        }
        pending = (saved, ours, restore)
        DispatchQueue.main.asyncAfter(deadline: .now() + readWindow, execute: restore)
    }

    /// Al salir (⌘Q): si tu portapapeles espera a devolverse, vuelve ya (la espera de 1,5 s no alcanza a correr).
    static func restoreNow() {
        guard let restore = pending?.restore else { return }
        restore.perform()
        restore.cancel()   // que la devolución programada no corra otra vez
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func sendCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.setIntegerValueField(.eventSourceUserData, value: marker)
        up?.setIntegerValueField(.eventSourceUserData, value: marker)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

/// Sonidos de empezar y terminar. Suenan en su propia cola: la primera vez que suena algo tras abrir la
/// app, macOS prepara la salida de audio y eso podía frenar el hilo principal casi un segundo (la píldora
/// y el micrófono esperaban, y un primer dictado corto salía vacío).
enum Sounds {
    private static let queue = DispatchQueue(label: "susurro.sounds", qos: .userInteractive)
    private static let startSound = player("Tink")
    private static let stopSound = player("Pop")

    private static func player(_ name: String) -> AVAudioPlayer? {
        let player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff"))
        player?.volume = 0.25
        return player
    }

    /// Al abrir la app: carga los sonidos y deja lista la salida de audio, sin sonar.
    static func warmUp() { queue.async { _ = startSound?.prepareToPlay(); _ = stopSound?.prepareToPlay() } }
    static func start() { play(startSound) }
    static func stop() { play(stopSound) }

    private static func play(_ sound: AVAudioPlayer?) {
        guard Prefs.sounds else { return }
        queue.async {
            guard let sound else { return }
            sound.currentTime = 0
            sound.play()
        }
    }
}
