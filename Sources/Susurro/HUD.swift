import AppKit
import SwiftUI

enum HUDControl: Equatable { case dictate, meeting, cancel, stop }

/// Medidas compartidas entre el dibujo (SwiftUI) y la detección del mouse (AppKit).
enum HUDLayout {
    static let bottomInset: CGFloat = 10
    static let collapsedPanel = CGSize(width: 120, height: 36)
    static let expandedPanel = CGSize(width: 320, height: 112)
    static let activePanel = CGSize(width: 320, height: 66)
    static let button: CGFloat = 30
    static let buttonSpacing: CGFloat = 6
    static let pillPadding: CGFloat = 4
    static var expandedPillHeight: CGFloat { button + pillPadding * 2 }
    static var buttonOffset: CGFloat { (button + buttonSpacing) / 2 }
    static let activeHeight: CGFloat = 30
    static let handsFreeButtonOffset: CGFloat = 50
}

/// Dónde va la píldora (y la tarjeta que sale de ella). De fábrica, abajo al centro de lo que deja libre el Dock:
/// la ventana va justo debajo del nivel del Dock para no taparle los íconos, así que con el Dock a la vista abajo
/// del todo quedaría escondida detrás. Si la arrastras, se queda donde la dejes (en cualquier pantalla, en la misma
/// proporción); soltarla cerca de su lugar de siempre la devuelve ahí.
@MainActor
enum PillPlace {
    /// El punto de apoyo: centro horizontal y borde de abajo de la ventana.
    static func anchor(on screen: NSScreen) -> NSPoint {
        let full = screen.frame, visible = screen.visibleFrame
        let d = UserDefaults.standard
        guard d.object(forKey: PrefKey.pillX) != nil else { return NSPoint(x: visible.midX, y: visible.minY + 2) }
        return NSPoint(x: full.minX + CGFloat(d.double(forKey: PrefKey.pillX)) * full.width,
                       y: full.minY + CGFloat(d.double(forKey: PrefKey.pillY)))
    }

    /// Una ventana de `size` apoyada en ese punto. El punto se ajusta para que quepa la ventana más grande
    /// (el menú abierto: 320 × 112) dentro de lo que dejan libre el Dock y la barra de menú: así no queda escondida
    /// detrás del Dock y todos los tamaños comparten el mismo centro (si no, cerca de un borde el menú se corría
    /// y se abría y cerraba solo).
    static func frame(_ size: CGSize, on screen: NSScreen) -> NSRect {
        let a = anchor(on: screen), v = screen.visibleFrame
        let big = HUDLayout.expandedPanel
        let cx = min(max(a.x, v.minX + big.width / 2), v.maxX - big.width / 2)
        let bottom = min(max(a.y, v.minY), v.maxY - big.height)
        var x = (cx - size.width / 2).rounded()
        x = min(max(x, screen.frame.minX), screen.frame.maxX - size.width)   // la tarjeta, más ancha, también cabe
        return NSRect(x: x, y: bottom.rounded(), width: size.width, height: size.height)
    }

    static var isCustom: Bool { UserDefaults.standard.object(forKey: PrefKey.pillX) != nil }

    /// Guarda dónde la soltaste. Cerca de su lugar de siempre (14 pt), vuelve a él.
    static func save(center: NSPoint, bottom: CGFloat, on screen: NSScreen) {
        let full = screen.frame, visible = screen.visibleFrame
        if abs(center.x - visible.midX) < 14, abs(bottom - (visible.minY + 2)) < 14 { return reset() }
        UserDefaults.standard.set(Double((center.x - full.minX) / max(full.width, 1)), forKey: PrefKey.pillX)
        UserDefaults.standard.set(Double(bottom - full.minY), forKey: PrefKey.pillY)
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: PrefKey.pillX)
        UserDefaults.standard.removeObject(forKey: PrefKey.pillY)
    }
}

/// La píldora flotante abajo de la pantalla (o donde la arrastres).
/// - En reposo: una cápsula pequeña que indica que Susurro está activo. Al pasar el mouse muestra
///   los botones Dictar (fn) y Escuchar reunión (⌥M).
/// - Mientras dictas: la onda de voz; mientras corrige: puntos que brillan.
@MainActor
final class HUD {
    static let shared = HUD()

    enum Mode: Equatable { case idle, listening, handsFree, processing, message(String) }

    nonisolated static let barCount = 11
    nonisolated static let meetingBars = 7

    final class Model: ObservableObject {
        @Published var mode: Mode = .idle
        @Published var visible = false
        @Published var expanded = false
        @Published var hovered: HUDControl?
        @Published var meetingActive = false
        @Published var level: CGFloat = 0
        @Published var jitter: [CGFloat] = Array(repeating: 1, count: HUD.barCount)
        /// Lo que oye la reunión (tu micrófono o la llamada, lo más fuerte), para la onda pequeña.
        @Published var meetingLevel: CGFloat = 0
        @Published var meetingJitter: [CGFloat] = Array(repeating: 1, count: HUD.meetingBars)
    }

    var onCancel: (() -> Void)?
    var onStop: (() -> Void)?
    var onDictate: (() -> Void)?
    var onMeeting: (() -> Void)?

    private let model = Model()
    private var panel: HUDPanel?
    private var screen: NSScreen?
    private var hideWork: DispatchWorkItem?
    private var resizeWork: DispatchWorkItem?
    private var smoothed: CGFloat = 0
    private var lastPush = Date.distantPast

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
    }

    // MARK: - Estados

    func show(_ mode: Mode) {
        hideWork?.cancel()
        resizeWork?.cancel()
        let panel = ensurePanel()
        let fromRest = !model.visible || model.mode == .idle
        if fromRest {
            smoothed = 0
            model.level = 0
        }
        setSize(HUDLayout.activePanel, followMouse: fromRest)
        panel.ignoresMouseEvents = true   // solo la píldora recibe el mouse (ver refreshPointer)
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
            model.mode = mode
            model.visible = true
            model.expanded = false
            model.hovered = nil
        }
        refreshPointer()
    }

    func push(level: Float) {
        guard model.visible, model.mode == .listening || model.mode == .handsFree else { return }
        // Sube rápido y baja suave, como un vúmetro.
        let target = CGFloat(sqrt(max(0, level)))
        smoothed = target > smoothed ? smoothed + (target - smoothed) * 0.65 : smoothed * 0.8 + target * 0.2
        let now = Date()
        guard now.timeIntervalSince(lastPush) > 0.04 else { return }
        lastPush = now
        model.level = smoothed
        model.jitter = (0..<HUD.barCount).map { _ in CGFloat.random(in: 0.5...1.0) }
    }

    /// `ifIdle`: avisos que no son del dictado (sugerencias, reuniones) no tapan la píldora mientras dictas.
    /// `then`: lo que vuelve a verse al terminar el aviso (otro dictado aún se pule); nil = reposo.
    func flash(_ text: String, ifIdle: Bool = false, then next: Mode? = nil) {
        // Con la píldora en reposo apagada, el modo se queda como estaba al ocultarse: cuenta lo visible.
        if ifIdle, model.visible, [.listening, .handsFree, .processing].contains(model.mode) { return }
        show(.message(text))
        // Los avisos largos se alcanzan a leer: más tiempo según el largo, hasta 3,5 s.
        let delay = max(1.3, min(3.5, Double(text.count) * 0.055))
        guard let next else { return hide(after: delay) }
        // Si antes cambia lo que pasa (el otro se pega o empiezas a dictar), show o hide cancelan esto.
        let work = DispatchWorkItem { [weak self] in self?.show(next) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Termina lo que se estaba mostrando y vuelve a la píldora en reposo (o se oculta si está desactivada).
    func hide(after delay: TimeInterval = 0) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settleNow() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func setMeetingActive(_ active: Bool) {
        meetingMe = 0
        meetingOthers = 0
        model.meetingLevel = 0
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.meetingActive = active }
    }

    private var meetingMe: CGFloat = 0
    private var meetingOthers: CGFloat = 0

    /// Nivel de la reunión (llega ~15 veces por segundo): `other` es el audio de la llamada.
    func pushMeeting(level: Float, other: Bool) {
        guard model.meetingActive else { return }
        let target = CGFloat(sqrt(max(0, level)))
        func smooth(_ v: CGFloat) -> CGFloat { target > v ? v + (target - v) * 0.7 : v * 0.6 + target * 0.4 }
        if other { meetingOthers = smooth(meetingOthers) } else { meetingMe = smooth(meetingMe) }
        model.meetingLevel = max(meetingMe, meetingOthers)
        model.meetingJitter = (0..<HUD.meetingBars).map { _ in CGFloat.random(in: 0.55...1.0) }
    }

    func debugMeetingLevel(_ level: CGFloat) {
        model.meetingLevel = level
        model.meetingJitter = [0.7, 0.95, 0.8, 1.0, 0.85, 0.9, 0.7]
    }

    /// Para capturas (`--hud-demo`): la píldora abierta como si el mouse estuviera encima.
    /// Para el modo captura: fija la onda de voz en un nivel y devuelve la imagen de la píldora.
    func debugLevels(_ level: CGFloat) {
        model.level = level
        model.jitter = [0.62, 0.9, 0.7, 1.0, 0.82, 0.95, 0.78, 1.0, 0.68, 0.88, 0.6]
    }

    /// En capturas, el punto rojo se dibuja encendido (si no, sale en su momento más tenue).
    static var snapshotting = false

    func debugSnapshot() -> NSBitmapImageRep? {
        guard let size = panel?.frame.size else { return nil }
        HUD.snapshotting = true
        defer { HUD.snapshotting = false }
        let renderer = ImageRenderer(content: HUDView(model: model).frame(width: size.width, height: size.height))
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = size
        return rep
    }

    func debugHover(_ control: HUDControl?) {
        settleNow()
        expand()
        model.hovered = control
    }

    private func settleNow() {
        if Prefs.idlePill {
            let panel = ensurePanel()
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                model.mode = .idle
                model.visible = true
                model.expanded = false
                model.hovered = nil
            }
            panel.ignoresMouseEvents = true
            panel.orderFrontRegardless()
            refreshPointer()
            scheduleResize(HUDLayout.collapsedPanel, after: 0.3)
        } else {
            withAnimation(.easeIn(duration: 0.15)) { model.visible = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, !self.model.visible else { return }
                self.panel?.orderOut(nil)
                // Oculta, la píldora no debe seguir animando (la ola de «Puliendo» gastaba CPU en una
                // ventana invisible) ni bloquear avisos. Un mensaje vacío es texto quieto; .idle no,
                // porque con una reunión activa el punto rojo anima sin parar.
                self.model.mode = .message("")
            }
        }
    }

    // MARK: - Mouse

    fileprivate func pointer(_ point: NSPoint?) {
        guard let width = panel?.frame.width else { return }
        switch model.mode {
        case .idle:
            if point != nil, !model.expanded { scheduleExpand() }
            if point == nil { cancelExpand() }
            if point == nil, model.expanded { collapse(); return }
            let control = point.flatMap { idleControl(at: $0, width: panel?.frame.width ?? width) }
            if control != model.hovered { withAnimation(.easeOut(duration: 0.12)) { model.hovered = control } }
        case .handsFree:
            let control = point.flatMap { handsFreeControl(at: $0, width: width) }
            if control != model.hovered { withAnimation(.easeOut(duration: 0.12)) { model.hovered = control } }
        default:
            break
        }
    }

    fileprivate func click(_ point: NSPoint) {
        guard let width = panel?.frame.width else { return }
        switch model.mode {
        case .idle:
            switch idleControl(at: point, width: width) {
            case .dictate: onDictate?()
            case .meeting: onMeeting?()
            default: break
            }
        case .handsFree:
            switch handsFreeControl(at: point, width: width) {
            case .cancel: onCancel?()
            case .stop: onStop?()
            default: break
            }
        default:
            break
        }
    }

    // MARK: - Que los clics pasen

    private var mouseMonitors: [Any] = []
    private var expandWork: DispatchWorkItem?

    /// Sigue el mouse en todo el Mac (sin permisos extra) para saber si está sobre la píldora.
    private func installMouseMonitors() {
        guard mouseMonitors.isEmpty else { return }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPointer() }
        }) { mouseMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.refreshPointer() }
            return event
        }) { mouseMonitors.append(local) }
    }

    /// Solo la píldora (y un margen pequeño) recibe el mouse; el espacio transparente a su alrededor
    /// deja pasar los clics a lo que esté debajo (el play de Spotify, por ejemplo).
    fileprivate func refreshPointer() {
        // Si el botón ya no está apretado y no llegó el «soltar» (la píldora se escondió en pleno arrastre),
        // se termina el arrastre aquí: si no, la píldora quedaba sin responder al mouse.
        if dragging, NSEvent.pressedMouseButtons & 1 == 0 { return endDrag() }
        guard let panel, panel.isVisible, !dragging else { return }
        let mouse = NSEvent.mouseLocation
        let inside = hotRect()?.contains(mouse) ?? false
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        pointer(inside ? NSPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY) : nil)
    }

    /// La zona que responde al mouse, en coordenadas de pantalla. Nada mientras dictas o corrige.
    private func hotRect() -> NSRect? {
        guard let panel, model.visible else { return nil }
        let f = panel.frame
        func pill(_ width: CGFloat, _ height: CGFloat) -> NSRect {
            NSRect(x: f.midX - width / 2, y: f.minY + HUDLayout.bottomInset - 5, width: width, height: height + 10)
        }
        switch model.mode {
        case .idle:
            if model.expanded {
                return pill(HUDLayout.button * 2 + HUDLayout.buttonSpacing + HUDLayout.pillPadding * 2 + 12,
                            HUDLayout.expandedPillHeight)
            }
            return model.meetingActive ? pill(84, 20) : pill(60, 12)
        case .handsFree:
            return pill(HUDLayout.handsFreeButtonOffset * 2 + 40, HUDLayout.activeHeight)
        default:
            return nil
        }
    }

    /// Para pruebas: el tamaño de la ventana de la píldora, la zona que responde y si deja pasar los clics.
    func debugHitInfo() -> String {
        guard let panel else { return "sin píldora" }
        let hot = hotRect().map { "\(Int($0.width))×\(Int($0.height)) pt" } ?? "ninguna"
        return "ventana \(Int(panel.frame.width))×\(Int(panel.frame.height)) pt · zona activa \(hot) · deja pasar clics: \(panel.ignoresMouseEvents ? "sí" : "no")"
    }

    func debugExpand(_ on: Bool) { on ? expand() : collapse() }

    /// Para pruebas: arrastra la píldora como lo haría el mouse (sin moverlo de verdad).
    func debugDrag(dx: CGFloat, dy: CGFloat) {
        guard let panel, beginDrag() else { return }
        drag(to: NSPoint(x: panel.frame.minX + dx, y: panel.frame.minY + dy))
        endDrag()
    }

    /// Para pruebas: dónde está la píldora y si quedó guardada.
    func debugPlace() -> String {
        guard let panel else { return "sin píldora" }
        let s = panel.screen?.frame ?? .zero
        return "centro x \(Int(panel.frame.midX - s.minX)) de \(Int(s.width)) · abajo a \(Int(panel.frame.minY - s.minY)) pt · "
            + (PillPlace.isCustom ? "guardada donde la dejaste" : "en su lugar de siempre")
    }

    /// El menú se abre si el mouse se detiene un momento sobre la píldora, no al pasar de largo.
    private func scheduleExpand() {
        guard expandWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.expandWork = nil
            guard self.model.mode == .idle, !self.model.expanded,
                  self.hotRect()?.contains(NSEvent.mouseLocation) == true else { return }
            self.expand()
        }
        expandWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func cancelExpand() {
        expandWork?.cancel()
        expandWork = nil
    }

    private func expand() {
        resizeWork?.cancel()
        setSize(HUDLayout.expandedPanel, followMouse: false)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.expanded = true }
    }

    private func collapse() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
            model.expanded = false
            model.hovered = nil
        }
        scheduleResize(HUDLayout.collapsedPanel, after: 0.28)
    }

    private func idleControl(at p: NSPoint, width: CGFloat) -> HUDControl? {
        guard model.expanded else { return nil }
        let centerY = HUDLayout.bottomInset + HUDLayout.expandedPillHeight / 2
        guard abs(p.y - centerY) <= HUDLayout.expandedPillHeight / 2 + 4 else { return nil }
        let dx = p.x - width / 2
        let reach = HUDLayout.button / 2 + 3
        if abs(dx + HUDLayout.buttonOffset) <= reach { return .dictate }
        if abs(dx - HUDLayout.buttonOffset) <= reach { return .meeting }
        return nil
    }

    private func handsFreeControl(at p: NSPoint, width: CGFloat) -> HUDControl? {
        let centerY = HUDLayout.bottomInset + HUDLayout.activeHeight / 2
        guard abs(p.y - centerY) <= HUDLayout.activeHeight / 2 + 3 else { return nil }
        let dx = p.x - width / 2
        if abs(dx + HUDLayout.handsFreeButtonOffset) <= 13 { return .cancel }
        if abs(dx - HUDLayout.handsFreeButtonOffset) <= 13 { return .stop }
        return nil
    }

    // MARK: - Ventana

    private func scheduleResize(_ size: CGSize, after delay: TimeInterval) {
        resizeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.mode == .idle, !self.model.expanded else { return }
            self.setSize(size, followMouse: true)
        }
        resizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func setSize(_ size: CGSize, followMouse: Bool) {
        guard let panel, !dragging else { return }   // al soltar se pone el tamaño que toque
        if followMouse || screen == nil || !NSScreen.screens.contains(where: { $0 == screen }) {
            let mouse = NSEvent.mouseLocation
            screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        }
        guard let screen else { return }
        panel.setFrame(PillPlace.frame(size, on: screen), display: true)
    }

    private func reposition() {
        guard let panel, !dragging else { return }
        setSize(panel.frame.size, followMouse: false)
    }

    /// Volver a su lugar de siempre (botón de Ajustes).
    func resetPosition() {
        PillPlace.reset()
        reposition()
    }

    // MARK: - Arrastrar

    fileprivate private(set) var dragging = false

    /// Al apretar el botón sobre la píldora: que el menú no se abra a mitad de un arrastre.
    fileprivate func pressBegan() { cancelExpand() }

    /// Se arrastra en reposo y en manos libres (cuando la píldora recibe el mouse); dictando no.
    fileprivate func beginDrag() -> Bool {
        guard panel != nil, model.mode == .idle || model.mode == .handsFree else { return false }
        dragging = true
        cancelExpand()
        resizeWork?.cancel()
        if model.hovered != nil { withAnimation(.easeOut(duration: 0.12)) { model.hovered = nil } }
        return true
    }

    fileprivate func drag(to origin: NSPoint) {
        guard let panel else { return }
        var o = origin
        if let s = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? panel.screen {
            let v = s.visibleFrame
            o.x = min(max(o.x, v.minX - panel.frame.width / 2 + 40), v.maxX - panel.frame.width / 2 - 40)
            o.y = min(max(o.y, v.minY), v.maxY - panel.frame.height)
        }
        panel.setFrameOrigin(o)
    }

    fileprivate func endDrag() {
        dragging = false
        guard let panel else { return }
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.minY)
        // La pantalla donde está la píldora (no su borde: con pantallas apiladas, el borde de abajo de la de
        // arriba también es el de arriba de la otra).
        let inside = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        if let target = NSScreen.screens.first(where: { NSPointInRect(inside, $0.frame) }) ?? panel.screen ?? NSScreen.main {
            screen = target
            PillPlace.save(center: center, bottom: panel.frame.minY, on: target)
            panel.setFrame(PillPlace.frame(currentSize, on: target), display: true)
        }
        refreshPointer()
    }

    /// El tamaño que toca para lo que muestra ahora.
    private var currentSize: CGSize {
        switch model.mode {
        case .idle: return model.expanded ? HUDLayout.expandedPanel : HUDLayout.collapsedPanel
        default: return HUDLayout.activePanel
        }
    }

    private func ensurePanel() -> HUDPanel {
        if let panel { return panel }
        let size = HUDLayout.collapsedPanel
        let panel = HUDPanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Justo debajo del Dock: con el Dock oculto, al aparecer recibe sus clics (antes la píldora tapaba
        // los íconos del centro). Sigue encima de las ventanas y, con .fullScreenAuxiliary, en pantalla completa.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let container = HUDContainerView(frame: NSRect(origin: .zero, size: size))
        container.hud = self
        container.autoresizingMask = [.width, .height]
        let host = NSHostingView(rootView: HUDView(model: model))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
        self.panel = panel
        installMouseMonitors()
        setSize(size, followMouse: true)
        return panel
    }
}

/// Panel que nunca toma el foco: la app de enfrente sigue recibiendo el teclado (y el texto pegado).
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Recibe el mouse (aunque Susurro no esté activa) y se lo pasa al HUD.
private final class HUDContainerView: NSView {
    weak var hud: HUD?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hud?.refreshPointer() }
    override func mouseMoved(with event: NSEvent) { hud?.refreshPointer() }
    override func mouseExited(with event: NSEvent) { hud?.refreshPointer() }
    // Un clic toca los botones; si el mouse se mueve más de 4 pt con el botón apretado, arrastra la píldora.
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private var dragging = false

    override func mouseDown(with event: NSEvent) {
        dragStart = (NSEvent.mouseLocation, window?.frame.origin ?? .zero)
        dragging = false
        hud?.pressBegan()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let hud else { return }
        let m = NSEvent.mouseLocation
        if !dragging {
            guard hypot(m.x - start.mouse.x, m.y - start.mouse.y) > 4, hud.beginDrag() else { return }
            dragging = true
            // Desde aquí, con el tamaño que la ventana tiene ahora (el menú pudo abrirse antes de arrastrar).
            dragStart = (m, window?.frame.origin ?? start.origin)
            return
        }
        hud.drag(to: NSPoint(x: start.origin.x + m.x - start.mouse.x, y: start.origin.y + m.y - start.mouse.y))
    }
    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; dragging = false }
        if dragging { hud?.endDrag(); return }
        hud?.click(convert(event.locationInWindow, from: nil))
    }
}

// MARK: - Dibujo

private struct HUDView: View {
    @ObservedObject var model: HUD.Model

    var body: some View {
        ZStack(alignment: .bottom) {
            if model.mode == .idle {
                IdlePill(model: model)
                    .transition(.scale(scale: 0.7, anchor: .bottom).combined(with: .opacity))
            } else {
                ActivePill(model: model)
                    .transition(.scale(scale: 0.7, anchor: .bottom).combined(with: .opacity))
            }
        }
        .scaleEffect(model.visible ? 1 : 0.55, anchor: .bottom)
        .opacity(model.visible ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, HUDLayout.bottomInset)
    }
}

/// En reposo: cápsula mínima. Con el mouse encima: botones Dictar y Reunión, con su atajo.
private struct IdlePill: View {
    @ObservedObject var model: HUD.Model

    var body: some View {
        VStack(spacing: 8) {
            if model.expanded, let control = model.hovered, let tip = tooltip(for: control) {
                TooltipBubble(label: tip.label, key: tip.key)
                    .offset(x: control == .dictate ? -HUDLayout.buttonOffset : HUDLayout.buttonOffset)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
            }
            if model.expanded {
                expandedPill.transition(.scale(scale: 0.45, anchor: .bottom).combined(with: .opacity))
            } else {
                restingPill.transition(.opacity)
            }
        }
    }

    private var restingPill: some View {
        Capsule()
            .fill(Theme.pill.opacity(0.92))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
            .overlay {
                if model.meetingActive {   // grabando: el punto rojo y una onda pequeña con lo que escucha
                    HStack(spacing: 6) {
                        RedDot(size: 6)
                        MiniWave(level: model.meetingLevel, jitter: model.meetingJitter)
                    }
                    .transition(.opacity)
                }
            }
            .frame(width: model.meetingActive ? 70 : 38, height: model.meetingActive ? 20 : 9)
            .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
    }

    private var expandedPill: some View {
        HStack(spacing: HUDLayout.buttonSpacing) {
            PillIcon(symbol: "mic.fill", hovered: model.hovered == .dictate)
            PillIcon(symbol: model.meetingActive ? "stop.fill" : "record.circle",
                     hovered: model.hovered == .meeting, red: model.meetingActive)
        }
        .padding(HUDLayout.pillPadding)
        .background(Capsule().fill(Theme.pill.opacity(0.96)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }

    private func tooltip(for control: HUDControl) -> (label: String, key: String)? {
        switch control {
        case .dictate: return ("Dictar", "fn")
        case .meeting: return (model.meetingActive ? "Terminar reunión" : "Escuchar reunión", "⌥M")
        default: return nil
        }
    }
}

private struct PillIcon: View {
    let symbol: String
    let hovered: Bool
    var red = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(red ? Color(hex: 0xF06A6E) : Color.white)   // Theme.red aclarado: se lee sobre la píldora oscura
            .frame(width: HUDLayout.button, height: HUDLayout.button)
            .background(Circle().fill(Color.white.opacity(hovered ? 0.16 : 0)))
            .overlay(Circle().strokeBorder(Color.white.opacity(hovered ? 0.28 : 0.1), lineWidth: 1))
    }
}

private struct TooltipBubble: View {
    let label: String
    let key: String

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 12, weight: .medium))
            Text(key).font(.system(size: 12, weight: .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Capsule().fill(Theme.pill.opacity(0.96)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        .fixedSize()
    }
}

private struct RedDot: View {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle().fill(Theme.red).frame(width: size, height: size)
            .opacity(dim && !HUD.snapshotting ? 0.35 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = !reduceMotion }   // con Reducir movimiento, el punto queda fijo
            .onChange(of: reduceMotion) { _, still in
                var quiet = Transaction(); quiet.disablesAnimations = true
                withTransaction(quiet) { dim = !still }
            }
    }
}

/// Mientras dictas: onda de voz; en manos libres, con ✕ y ■; mientras corrige, puntos que brillan.
private struct ActivePill: View {
    @ObservedObject var model: HUD.Model

    var body: some View {
        content
            .padding(.horizontal, model.mode == .handsFree ? 6 : 13)
            .frame(height: HUDLayout.activeHeight)
            .background(Capsule().fill(Theme.pill.opacity(0.95)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.32), radius: 12, y: 5)
            // Margen transparente: un aviso largo se recorta con «…» antes del borde de la ventana,
            // con espacio para la sombra.
            .padding(.horizontal, 14)
    }

    @ViewBuilder private var content: some View {
        switch model.mode {
        case .listening:
            Waveform(level: model.level, jitter: model.jitter)
        case .handsFree:
            HStack(spacing: 9) {
                RoundButton(symbol: "xmark", fill: Color.white.opacity(model.hovered == .cancel ? 0.3 : 0.16))
                Waveform(level: model.level, jitter: model.jitter)
                RoundButton(symbol: "stop.fill",
                            fill: Theme.red.opacity(model.hovered == .stop ? 1 : 0.88))
            }
        case .processing:
            ThinkingWave()
        case .message(let text):
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
                .minimumScaleFactor(0.9)   // «Sugerencia para tu Diccionario: «Kubernetes»» cabe entera
                // Sin fixedSize: lo que no cabe en la píldora se corta al final, no por los dos lados.
                .truncationMode(.tail)
        case .idle:
            EmptyView()
        }
    }
}

/// La onda pequeña de la reunión: siete barras que suben con lo que se escucha.
private struct MiniWave: View {
    let level: CGFloat
    let jitter: [CGFloat]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<HUD.meetingBars, id: \.self) { i in
                Capsule().fill(Color.white.opacity(0.92)).frame(width: 2, height: height(i))
            }
        }
        .frame(height: 12)
        .animation(.easeOut(duration: 0.14), value: level)
    }

    private func height(_ i: Int) -> CGFloat {
        let center = CGFloat(HUD.meetingBars - 1) / 2
        let d = abs(CGFloat(i) - center) / center
        return max(2, 2 + 10 * level * (1 - 0.55 * d * d) * jitter[i])
    }
}

/// Barras más altas al centro; en silencio quedan como una fila de puntos.
private struct Waveform: View {
    let level: CGFloat
    let jitter: [CGFloat]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<HUD.barCount, id: \.self) { i in
                Capsule()
                    .fill(Theme.pillBar.opacity(0.94))
                    .frame(width: 3, height: height(i))
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.12), value: level)
    }

    private func height(_ i: Int) -> CGFloat {
        let center = CGFloat(HUD.barCount - 1) / 2
        let d = abs(CGFloat(i) - center) / center
        let envelope = 1 - 0.62 * d * d
        return max(3, 3 + 15 * level * envelope * jitter[i])
    }
}

/// Mientras corrige: los puntos brillan en ola. Con Reducir movimiento quedan quietos.
private struct ThinkingWave: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            HStack(spacing: 3) {
                ForEach(0..<HUD.barCount, id: \.self) { _ in
                    Capsule().fill(Theme.pillBar.opacity(0.6)).frame(width: 3, height: 5)
                }
            }
            .frame(height: 18)
        } else {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 3) {
                    ForEach(0..<HUD.barCount, id: \.self) { i in
                        let p = (sin(t * 6 - Double(i) * 0.6) + 1) / 2
                        Capsule()
                            .fill(Theme.pillBar.opacity(0.35 + 0.6 * p))
                            .frame(width: 3, height: 3 + 4 * CGFloat(p))
                    }
                }
                .frame(height: 18)
            }
        }
    }
}

private struct RoundButton: View {
    let symbol: String
    let fill: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 7.5, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: 19, height: 19)
            .background(Circle().fill(fill))
    }
}
