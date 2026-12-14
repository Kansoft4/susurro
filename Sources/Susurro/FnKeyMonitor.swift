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

    /// Cuánto tardó Susurro en enterarse de la última tecla fn, en segundos. Si el Mac está cargado
    /// o el hilo principal estaba ocupado, se nota aquí (va al registro de uso de cada dictado).
    nonisolated(unsafe) private(set) static var lastFnLag: Double?

    /// Segundos desde la hora que macOS le puso a la tecla. Según el Mac viene en nanosegundos o en
    /// "ticks" del reloj: se acepta la lectura que dé un valor razonable.
    static func secondsSince(_ timestamp: CGEventTimestamp) -> Double? {
        guard timestamp > 0 else { return nil }
        let ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if ns >= timestamp, ns - timestamp < 30_000_000_000 { return Double(ns - timestamp) / 1e9 }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let ticks = mach_absolute_time()
        guard ticks >= timestamp, base.denom > 0 else { return nil }
        let seconds = Double(ticks - timestamp) * Double(base.numer) / Double(base.denom) / 1e9
        return seconds < 30 ? seconds : nil
    }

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
            // Mientras estuvo apagado pudo perderse el soltar (o presionar) fn: se pone al día.
            let down = CGEventSource.flagsState(.combinedSessionState).contains(.maskSecondaryFn)
            if down != fnIsDown { fnIsDown = down; _ = emit(down ? .fnDown : .fnUp) }
            return pass
        }
        // El ⌘V con el que Susurro pega no es una tecla tuya (no debe cortar un dictado en curso).
        if event.getIntegerValueField(.eventSourceUserData) == Paster.marker { return pass }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .flagsChanged:
            if keyCode == kVK_Function {
                let down = event.flags.contains(.maskSecondaryFn)
                if down != fnIsDown {
                    fnIsDown = down
                    if down { Self.lastFnLag = Self.secondsSince(event.timestamp) }
                    _ = emit(down ? .fnDown : .fnUp)
                }
            } else if fnIsDown {
                _ = emit(.otherKey)
            }
        case .keyDown:
            // Teclados con 🌐 mandan esta tecla tras un toque corto de fn: la ocultamos
            // para que no se abra el selector de emojis mientras dictas.
            if keyCode == 179 { return nil }
            // Dejar una tecla apretada la repite: esas repeticiones son la misma pulsación, no una nueva.
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            // ⌥M: empezar o terminar una reunión.
            let flags = event.flags
            if keyCode == kVK_ANSI_M, flags.contains(.maskAlternate),
               !flags.contains(.maskCommand), !flags.contains(.maskControl), !flags.contains(.maskShift) {
                // Soltarla un poco tarde terminaba al instante la reunión que acababa de empezar.
                // La pulsación original ya se tragó: sus repeticiones tampoco llegan a la app.
                if isRepeat { return nil }
                if emit(.meetingShortcut) { return nil }
            }
            // El espacio que pasó a manos libres: si se deja apretado, sus repeticiones no escriben
            // espacios en la app. Una pulsación nueva sí pasa (por si se perdió el soltar).
            if keyCode == kVK_Space, swallowSpaceUp, isRepeat { return nil }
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
