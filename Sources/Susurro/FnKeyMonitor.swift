import AppKit
import Carbon.HIToolbox

/// Escucha la tecla fn (🌐) en todo el sistema. Necesita el permiso de Accesibilidad.
final class FnKeyMonitor {
    enum Event { case fnDown, fnUp, space, escape, otherKey, meetingShortcut }

    /// Devuelve true para "tragarse" la tecla (que no llegue a la app de enfrente).
    var handler: ((Event) -> Bool)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var fnIsDown = false
    private var swallowSpaceUp = false

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<FnKeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
            return monitor.handle(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        fnIsDown = false
    }

    private func emit(_ e: Event) -> Bool { handler?(e) ?? false }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .flagsChanged:
            if keyCode == kVK_Function {
                let down = event.flags.contains(.maskSecondaryFn)
                if down != fnIsDown {
                    fnIsDown = down
                    _ = emit(down ? .fnDown : .fnUp)
                }
            } else if fnIsDown {
                _ = emit(.otherKey)
            }
        case .keyDown:
            // Teclados con 🌐 mandan esta tecla tras un toque corto de fn: la ocultamos
            // para que no se abra el selector de emojis mientras dictas.
            if keyCode == 179 { return nil }
            // ⌥M: empezar o terminar una reunión.
            let flags = event.flags
            if keyCode == kVK_ANSI_M, flags.contains(.maskAlternate),
               !flags.contains(.maskCommand), !flags.contains(.maskControl), !flags.contains(.maskShift) {
                if emit(.meetingShortcut) { return nil }
            }
            if keyCode == kVK_Space, fnIsDown {
                if emit(.space) { swallowSpaceUp = true; return nil }
            } else if keyCode == kVK_Escape {
                if emit(.escape) { return nil }
            } else if fnIsDown {
                _ = emit(.otherKey)
            }
        case .keyUp:
            if keyCode == 179 { return nil }
            if keyCode == kVK_Space, swallowSpaceUp { swallowSpaceUp = false; return nil }
        default:
            break
        }
        return pass
    }
}
