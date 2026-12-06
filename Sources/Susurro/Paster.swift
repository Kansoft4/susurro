import AppKit

/// Pega el texto donde esté el cursor (Cmd+V simulado) y luego devuelve tu portapapeles como estaba.
enum Paster {
    static func paste(_ text: String) {
        let pb = NSPasteboard.general
        let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        // Los gestores de portapapeles ignoran este tipo: el dictado no ensucia tu historial.
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let ours = pb.changeCount

        sendCommandV()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard pb.changeCount == ours else { return }
            pb.clearContents()
            if !saved.isEmpty { pb.writeObjects(saved) }
        }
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
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

enum Sounds {
    private static let startSound: NSSound? = { let s = NSSound(named: "Tink"); s?.volume = 0.25; return s }()
    private static let stopSound: NSSound? = { let s = NSSound(named: "Pop"); s?.volume = 0.25; return s }()
    static func start() { guard Prefs.sounds else { return }; startSound?.stop(); startSound?.play() }
    static func stop() { guard Prefs.sounds else { return }; stopSound?.stop(); stopSound?.play() }
}
