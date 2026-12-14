import AppKit
import ApplicationServices
import SwiftUI

/// Dónde iba a caer el texto dictado.
enum PasteTarget: String {
    case text      // un campo de texto: se pega como siempre
    case none      // algo que no es texto (un botón, una lista, el escritorio): no se pega, se muestra la tarjeta
    case unknown   // la app no lo dice: se pega igual y además se muestra la tarjeta, por si no entró

    private static let textRoles: Set<String> = [
        kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField",
    ]
    /// Controles que seguro no reciben texto.
    private static let nonTextRoles: Set<String> = [
        kAXButtonRole, kAXListRole, kAXOutlineRole, kAXTableRole, kAXRowRole, kAXCellRole, kAXImageRole,
        kAXStaticTextRole, "AXLink", kAXMenuItemRole, kAXMenuBarItemRole, kAXMenuButtonRole, kAXCheckBoxRole,
        kAXRadioButtonRole, kAXSliderRole, kAXPopUpButtonRole, kAXTabGroupRole, kAXToolbarRole,
        kAXDisclosureTriangleRole, kAXBrowserRole, "AXDockItem", kAXColumnRole, "AXWebArea",
    ]

    private static var prepared: Set<pid_t> = []

    /// Las apps hechas con Electron (Slack, Claude, VS Code, Notion…) solo describen lo que tienen en pantalla
    /// si se les pide. Se les pide al empezar a dictar, así al pegar ya se sabe si hay un campo de texto.
    @MainActor static func prepare() {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              !prepared.contains(app.processIdentifier), let bundle = app.bundleURL else { return }
        let pid = app.processIdentifier
        prepared.insert(pid)
        // Fuera del hilo principal: esto se hace al presionar fn y la otra app puede tardar en responder.
        DispatchQueue.global(qos: .userInitiated).async {
            let electron = bundle.appending(path: "Contents/Frameworks/Electron Framework.framework")
            guard FileManager.default.fileExists(atPath: electron.path) else { return }
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, 0.2)
            AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    /// Mira el elemento con el foco antes de pegar. Sin permiso de Accesibilidad no se puede saber.
    /// Fuera del hilo principal: si la otra app tarda en responder, Susurro (y el teclado) no se congelan.
    nonisolated static func current() -> PasteTarget {
        if let forced = ProcessInfo.processInfo.environment["SUSURRO_PASTE_TARGET"], let t = PasteTarget(rawValue: forced) {
            return t   // pruebas
        }
        guard AXIsProcessTrusted() else { return .unknown }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .unknown }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)

        let role = string(element, kAXRoleAttribute) ?? ""
        if textRoles.contains(role) { return .text }
        var editable: CFTypeRef?   // páginas web: un bloque editable dentro de la página
        if AXUIElementCopyAttributeValue(element, "AXEditableAncestor" as CFString, &editable) == .success, editable != nil {
            return .text
        }
        var settable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue,
           !nonTextRoles.contains(role) {
            return .text
        }
        return nonTextRoles.contains(role) ? .none : .unknown
    }

    /// Para pruebas: qué app está enfrente, qué tiene el foco y qué haría Susurro.
    @MainActor static func describe() -> String {
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        var role = "—"
        var focused: CFTypeRef?
        let system = AXUIElementCreateSystemWide()
        if AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
           let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let element = focused as! AXUIElement
            role = [string(element, kAXRoleAttribute), string(element, kAXSubroleAttribute)].compactMap { $0 }.joined(separator: "/")
        }
        prepare()
        return "\(app) · \(role) → \(current().rawValue)"
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}

/// Cuando no hay dónde pegar: la píldora se abre y se convierte en una tarjeta con el texto y «Copiar».
/// Una barra se va acortando mientras queda tiempo para copiar; al final la tarjeta vuelve a ser píldora.
/// Con el mouse encima, espera.
@MainActor
final class ResultCard {
    static let shared = ResultCard()
    static let lifetime: TimeInterval = ProcessInfo.processInfo.environment["SUSURRO_CARD_SECONDS"].flatMap(Double.init) ?? 8

    final class Model: ObservableObject {
        @Published var text = ""
        @Published var pasted = false        // también se intentó pegar (no se sabía si había campo)
        @Published var moved = false         // no se pegó porque cambiaste de app mientras se pulía
        @Published var copied = false
        @Published var visible = false
        @Published var open = false            // abierta como tarjeta (si no, es la píldora)
        @Published var secondsLeft = 0
        @Published var progress: CGFloat = 1   // 1 → 0: el tiempo que le queda
        @Published var hovering = false
        var cardSize: CGSize = .zero           // lo que mide la tarjeta (para saber si el mouse está encima)
    }

    private let model = Model()
    private var panel: CardPanel?
    private var timer: Timer?
    private var remaining: TimeInterval = 0
    /// Sube con cada tarjeta nueva: el cierre de la anterior no debe esconder la nueva.
    private var generation = 0
    private var lastTick = Date()
    private var mouseMonitors: [Any] = []

    static let width: CGFloat = 380

    func show(_ text: String, pasted: Bool, moved: Bool = false) {
        generation += 1
        model.text = text
        model.pasted = pasted
        model.moved = moved
        model.copied = false
        model.progress = 1
        model.hovering = false
        remaining = Self.lifetime
        model.secondsLeft = Int(Self.lifetime)
        let panel = ensurePanel()
        place(panel)
        // Arranca con la forma de la píldora, en el mismo sitio, y se abre.
        model.open = false
        model.visible = true
        panel.ignoresMouseEvents = true   // hasta que el mouse esté sobre la tarjeta: lo de debajo sigue usable
        panel.orderFrontRegardless()
        installMouseMonitors()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            withAnimation(.spring(response: 0.46, dampingFraction: 0.8)) { self?.model.open = true }
        }
        startTimer()
        // Si el mouse ya estaba donde se abre la tarjeta, que la pause y reciba el clic sin tener que
        // moverlo. A los 0,5 s ya terminó de abrirse y su tamaño está medido.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.refreshPointer() }
    }

    /// Al empezar otro dictado la tarjeta tapaba la píldora; se cierra, salvo que la estés mirando.
    func dismissIfNotHovered() {
        guard model.visible, !model.hovering else { return }
        dismiss()
    }

    func copy() {
        if let test = ProcessInfo.processInfo.environment["SUSURRO_TEST_PASTEBOARD"] {   // pruebas: no toca tu portapapeles
            let pb = NSPasteboard(name: NSPasteboard.Name(test))
            pb.clearContents()
            pb.setString(model.text, forType: .string)
        } else {
            Paster.copy(model.text)
        }
        Metrics.log("card_copy", ["words": TextUtil.words(model.text).count])
        withAnimation(.easeOut(duration: 0.15)) { model.copied = true }
        remaining = min(remaining, 1.0)
    }

    func dismiss() {
        timer?.invalidate()
        timer = nil
        // Vuelve a ser píldora y se desvanece sobre la píldora de verdad.
        withAnimation(.spring(response: 0.34, dampingFraction: 0.92)) { model.open = false }
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
            guard let self, self.generation == gen else { return }
            withAnimation(.easeOut(duration: 0.16)) { self.model.visible = false }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.48) { [weak self] in
            guard let self, self.generation == gen, !self.model.visible else { return }
            self.panel?.orderOut(nil)
            self.removeMouseMonitors()
        }
    }

    // MARK: - Que los clics pasen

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

    private func removeMouseMonitors() {
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors = []
    }

    /// Solo la tarjeta recibe el mouse (y entonces espera); el espacio transparente deja pasar los clics.
    private func refreshPointer() {
        guard let panel, panel.isVisible else { return }
        let size = model.cardSize
        let f = panel.frame
        let card = NSRect(x: f.midX - size.width / 2, y: f.minY + HUDLayout.bottomInset,
                          width: size.width, height: size.height).insetBy(dx: -4, dy: -4)
        let inside = model.open && size != .zero && card.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        if inside != model.hovering { setHovering(inside) }
    }

    fileprivate func setHovering(_ hovering: Bool) {
        model.hovering = hovering
        if !hovering, !model.copied { remaining = max(remaining, 2.5) }   // al salir, un respiro para alcanzar a leer
    }

    private func startTimer() {
        timer?.invalidate()
        lastTick = Date()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        if !model.hovering || model.copied { remaining -= dt }
        model.progress = CGFloat(max(0, min(1, remaining / Self.lifetime)))
        let left = Int(max(0, remaining).rounded(.up))
        if left != model.secondsLeft { model.secondsLeft = left }
        if remaining <= 0 { dismiss() }
    }

    // MARK: - Ventana

    private func size() -> CGSize {
        let bounds = (model.text as NSString).boundingRect(
            with: NSSize(width: Self.width - 36, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: 13.5)])
        let lines = min(6, max(1, Int((bounds.height / 16.5).rounded(.up))))
        let textHeight = CGFloat(lines) * 18
        return CGSize(width: Self.width + 40, height: textHeight + 120 + HUDLayout.bottomInset + 30)   // + margen para la sombra
    }

    private func place(_ panel: CardPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let size = size()
        // En el mismo sitio que la píldora: crece hacia arriba desde ella.
        panel.setFrame(NSRect(x: (frame.midX - size.width / 2).rounded(), y: frame.minY + 2,
                              width: size.width, height: size.height), display: true)
    }

    private func ensurePanel() -> CardPanel {
        if let panel { return panel }
        let panel = CardPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 160),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)   // encima de la píldora
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let container = CardContainerView(frame: panel.contentLayoutRect)
        container.card = self
        container.autoresizingMask = [.width, .height]
        let host = FirstClickHostingView(rootView: CardView(model: model, copy: { [weak self] in self?.copy() },
                                                           close: { [weak self] in self?.dismiss() }))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
        self.panel = panel
        return panel
    }

    /// Para pruebas: lo que mide la tarjeta, la zona que responde y si deja pasar los clics.
    func debugHitInfo() -> String {
        guard let panel else { return "sin tarjeta" }
        return "ventana \(Int(panel.frame.width))×\(Int(panel.frame.height)) · tarjeta medida \(Int(model.cardSize.width))×\(Int(model.cardSize.height)) · abierta \(model.open) · deja pasar clics \(panel.ignoresMouseEvents)"
    }

    /// Para pruebas: dónde queda el botón Copiar en la pantalla, y si ya se copió.
    func debugCopyButton() -> NSPoint? {
        guard let panel, model.cardSize != .zero else { return nil }
        let f = panel.frame
        return NSPoint(x: f.midX + model.cardSize.width / 2 - 18 - 45, y: f.minY + HUDLayout.bottomInset + 14 + 5 + 10 + 15)
    }
    var debugCopied: Bool { model.copied }

    /// Para capturas: la tarjeta como imagen.
    func debugSnapshot(_ text: String, pasted: Bool, open: Bool = true) -> NSBitmapImageRep? {
        model.text = text
        model.pasted = pasted
        model.moved = false
        model.copied = false
        model.progress = 0.62
        model.secondsLeft = 5
        model.visible = true
        model.open = open
        let size = size()
        let renderer = ImageRenderer(content: CardView(model: model, copy: {}, close: {})
            .frame(width: size.width, height: size.height))
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = size
        model.visible = false
        return rep
    }
}

/// No toma el foco: la app de enfrente sigue siendo la activa.
private final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Los botones responden al primer clic aunque Susurro no esté activa.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Contenedor de la tarjeta: responde al primer clic aunque Susurro no esté activa.
private final class CardContainerView: NSView {
    weak var card: ResultCard?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}


private struct CardView: View {
    @ObservedObject var model: ResultCard.Model
    let copy: () -> Void
    let close: () -> Void

    /// La forma de la píldora mientras corrige: de ahí sale la tarjeta y ahí vuelve.
    private let pillSize = CGSize(width: 90, height: HUDLayout.activeHeight)

    var body: some View {
        let radius: CGFloat = model.open ? 18 : pillSize.height / 2
        content
            .frame(width: ResultCard.width)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(model.open ? 1 : 0)
            .animation(.easeOut(duration: model.open ? 0.22 : 0.1).delay(model.open ? 0.12 : 0), value: model.open)
            .frame(width: model.open ? ResultCard.width : pillSize.width,
                   height: model.open ? nil : pillSize.height, alignment: .bottom)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.pill.opacity(model.open ? 1 : 0.95)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(model.open ? 0.08 : 0.14), lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(GeometryReader { geo in   // lo que mide de verdad, para saber si el mouse está encima
                Color.clear
                    .onAppear { model.cardSize = geo.size }
                    .onChange(of: geo.size) { _, size in model.cardSize = size }
            })
            .shadow(color: .black.opacity(0.3), radius: model.open ? 16 : 12, y: model.open ? 6 : 5)
            .opacity(model.visible ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, HUDLayout.bottomInset)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if let star = Brand.starTight {
                    Image(nsImage: star).resizable().interpolation(.high).scaledToFit().frame(width: 12, height: 12)
                }
                Text(model.pasted ? "Si no se pegó, cópialo aquí"
                     : model.moved ? "Cambiaste de app · cópialo aquí" : "No había dónde pegar")
                    .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.55))
                        .frame(width: 22, height: 22).background(Circle().fill(.white.opacity(0.08)))
                }
                .buttonStyle(.plain).help("Cerrar")
            }
            Text(model.text)
                .font(.system(size: 13.5)).foregroundStyle(.white).lineSpacing(1.5)
                .lineLimit(6).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Group {
                    if model.copied { Text("Pégalo con ⌘V") }
                    else if model.hovering { Text("En pausa mientras lo miras") }
                    else { Text("Se cierra en \(model.secondsLeft) s").monospacedDigit() }
                }
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                Spacer()
                Button(action: copy) {
                    HStack(spacing: 6) {
                        Image(systemName: model.copied ? "checkmark" : "doc.on.doc").font(.system(size: 11, weight: .bold))
                        Text(model.copied ? "Copiado" : "Copiar").font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(Theme.onPillButton)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(Theme.pillButton))
                }
                .buttonStyle(.plain).disabled(model.copied)
            }
            // El tiempo que queda para copiar: la barra se va recogiendo hacia la izquierda.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.1))
                    Capsule().fill(Theme.accent.opacity(model.hovering ? 0.45 : 1))
                        .frame(width: max(0, geo.size.width * model.progress))
                }
            }
            .frame(height: 3)
            .padding(.top, 2)
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 14)
    }
}
