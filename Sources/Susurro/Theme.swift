import AppKit
import SwiftUI

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }

    /// Color que cambia solo entre modo claro y oscuro.
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }
}

/// La marca de Susurro: Turba, Verde hoja y Lino (paleta final). Para comparar con las anteriores:
/// `SUSURRO_BRAND=original|chocolate|naranja` y `SUSURRO_BRAND_DIR=<carpeta del kit de logo>`.
enum Brand: String {
    case original, chocolate, naranja, verde
    static let current = Brand(rawValue: ProcessInfo.processInfo.environment["SUSURRO_BRAND"] ?? "") ?? .verde

    struct Palette {
        let bg, sidebar, card, ink, muted, faint, line, hover: (UInt32, UInt32)
        let accent: UInt32
        let brand: [UInt32]
        let onBrand: UInt32
        let pill: UInt32
        let pillBar: UInt32
        /// Botones: un color liso, sin degradado ni brillo (claro, oscuro). nil = el degradado de la marca.
        var button: (UInt32, UInt32)? = nil
        var onButton: (UInt32, UInt32)? = nil
        /// Botones sobre la píldora oscura (la tarjeta de Copiar).
        var pillButton: UInt32? = nil
        var onPillButton: UInt32? = nil
    }

    var palette: Palette {
        switch self {
        case .original:
            return Palette(bg: (0xF8F6F2, 0x171615), sidebar: (0xF0EDE7, 0x1D1C1A), card: (0xFFFFFF, 0x222120),
                           ink: (0x1D1B18, 0xF3F1ED), muted: (0x75706A, 0xA29D95), faint: (0xA8A39B, 0x6E6962),
                           line: (0xE7E3DB, 0x302E2B), hover: (0xE7E3DB, 0x2A2826), accent: 0x6D4AE0,
                           brand: [0x2B2170, 0x6D4AE0, 0xEC7598], onBrand: 0xFFFFFF, pill: 0x0A0A0B, pillBar: 0xFFFFFF)
        case .chocolate:   // crema, chocolate y durazno
            return Palette(bg: (0xFBF1E5, 0x2E221C), sidebar: (0xF5E7D8, 0x281E19), card: (0xFFF9F2, 0x3A2B24),
                           ink: (0x49342B, 0xFBF1E5), muted: (0x8C7366, 0xD2BCAD), faint: (0xB9A394, 0x9A8274),
                           line: (0xEEDFCF, 0x4A3830), hover: (0xF1E2D2, 0x45342B), accent: 0xE39572,
                           brand: [0xEDA987, 0xE8987A], onBrand: 0x49342B, pill: 0x49342B, pillBar: 0xEDA987)
        case .naranja:     // gris claro, negro y naranja
            return Palette(bg: (0xF0EFEF, 0x0B0B0B), sidebar: (0xE8E7E7, 0x121212), card: (0xFFFFFF, 0x1A1A1A),
                           ink: (0x0A0A0A, 0xF0EFEF), muted: (0x5F5F5F, 0xA6A6A6), faint: (0x9C9C9C, 0x6B6B6B),
                           line: (0xDDDCDC, 0x2A2A2A), hover: (0xE3E2E2, 0x242424), accent: 0xFE9104,
                           brand: [0xFE9104, 0xFFA733], onBrand: 0x000000, pill: 0x000000, pillBar: 0xFE9104)
        case .verde:       // Turba #1B211D (letras), Verde hoja #2D875B (estrella), Lino #F3EFE2 (fondo)
            // Botones en Musgo #354638 (en oscuro, Liquen #A5AC91): lisos y sobrios, sin el brillo del verde vivo.
            return Palette(bg: (0xF3EFE2, 0x141915), sidebar: (0xEBE6D6, 0x1B211D), card: (0xFBF9F3, 0x212823),
                           ink: (0x1B211D, 0xF3EFE2), muted: (0x5B625C, 0xA9ADA4), faint: (0x939890, 0x6C736B),
                           line: (0xE1DBCA, 0x2B332E), hover: (0xE6E0CF, 0x272F2A), accent: 0x2D875B,
                           brand: [0x2D875B, 0x2D875B], onBrand: 0xFFFFFF, pill: 0x1B211D, pillBar: 0x3A9E6C,
                           button: (0x354638, 0xA5AC91), onButton: (0xF3EFE2, 0x1B211D),
                           pillButton: 0xA5AC91, onPillButton: 0x1B211D)
        }
    }

    /// Una pieza del logo: un PNG cuyo nombre contenga `name`, dentro de la app (Resources/Marca)
    /// o en la carpeta de un kit de logo (`SUSURRO_BRAND_DIR`, subcarpeta 01-png-sin-fondo).
    static func image(_ name: String) -> NSImage? {
        guard current != .original else { return nil }
        let folder: URL
        if let dir = ProcessInfo.processInfo.environment["SUSURRO_BRAND_DIR"] {
            folder = URL(fileURLWithPath: dir).appending(path: "01-png-sin-fondo")
        } else if let resources = Bundle.main.resourceURL {
            folder = resources.appending(path: "Marca")
        } else {
            return nil
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard let file = files.sorted().first(where: { $0.contains(name) && $0.hasSuffix(".png") }) else { return nil }
        return NSImage(contentsOf: folder.appending(path: file))
    }
    static let star = image("estrella")
    static let wordmark = image("letras")
    /// Sin el margen transparente de los PNG, para medir el logo al punto.
    static let starTight = star.flatMap(trimmed)
    static let wordmarkTight = wordmark.flatMap(trimmed)
    /// Cómo va la estrella junto a «susurro», en proporción a la altura de las letras: su alto, el espacio
    /// antes de ella y cuánto sube. En el logo final mide el 80 % de las letras (medido en «Logo completo»).
    static var starInLogo: (height: CGFloat, gap: CGFloat, lift: CGFloat) {
        current == .verde ? (0.80, 0.36, 0.02) : (1, 0.35, 0)
    }

    /// Recorta el margen transparente de una imagen.
    static func trimmed(_ image: NSImage) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where pixels[(y * w + x) * 4 + 3] > 8 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY,
              let cropped = cg.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
        else { return image }
        return NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
    }

    /// La estrella en blanco y negro para la barra de menú (macOS la pinta según el tema).
    static let menuBarStar: NSImage? = {
        guard let star else { return nil }
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            star.draw(in: rect.insetBy(dx: -2, dy: -2))
            return true
        }
        icon.isTemplate = true
        return icon
    }()
}

/// Lino, Turba y Verde hoja. El verde es el acento (botones, gráficos, píldora); el texto, Turba.
enum Theme {
    private static let p = Brand.current.palette
    static let bg = Color.adaptive(p.bg.0, p.bg.1)
    static let sidebar = Color.adaptive(p.sidebar.0, p.sidebar.1)
    static let card = Color.adaptive(p.card.0, p.card.1)
    static let ink = Color.adaptive(p.ink.0, p.ink.1)
    static let muted = Color.adaptive(p.muted.0, p.muted.1)
    static let faint = Color.adaptive(p.faint.0, p.faint.1)
    static let line = Color.adaptive(p.line.0, p.line.1)
    static let hover = Color.adaptive(p.hover.0, p.hover.1)
    static let accent = Color(hex: p.accent)
    /// Fondo de la sección elegida en la barra lateral: el color de marca muy suave.
    static let selection = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(hex: p.accent).withAlphaComponent(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.18 : 0.10)
    })
    static let red = Color(hex: 0xE5484D)
    /// Verde de «listo» y «permitido»: con la marca verde, el mismo Verde hoja (si no, se verían dos verdes).
    static let green = Brand.current == .verde ? Color(hex: p.accent) : Color(hex: 0x30A46C)
    /// Avisos. En claro, un ocre más oscuro: el ámbar vivo sobre Lino quedaba en 2:1 y no se leía.
    static let amber = Color.adaptive(0x946300, 0xE5A000)
    static let brand = LinearGradient(colors: p.brand.map { Color(hex: $0) }, startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Texto e íconos sobre el color de marca.
    static let onBrand = Color(hex: p.onBrand)
    /// Botones principales: color liso si la marca lo define; si no, el degradado de la marca.
    static let buttonFill = p.button.map { AnyShapeStyle(Color.adaptive($0.0, $0.1)) } ?? AnyShapeStyle(brand)
    static let onButton = p.onButton.map { Color.adaptive($0.0, $0.1) } ?? onBrand
    /// Botones sobre la píldora oscura (Copiar).
    static let pillButton = p.pillButton.map { Color(hex: $0) } ?? accent
    static let onPillButton = p.onPillButton.map { Color(hex: $0) } ?? onBrand
    /// La píldora flotante.
    static let pill = Color(hex: p.pill)
    static let pillBar = Color(hex: p.pillBar)

    /// El serif del sistema (New York): solo para el logo de respaldo, si faltan los PNG de la marca.
    /// Los títulos van en SF, como el resto de la app.
    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

// MARK: - Piezas reutilizables

/// Singular o plural según la cantidad ("1 dictado", "2 dictados"): un texto fijo en plural se lee mal con 1.
func plural(_ n: Int, _ uno: String, _ varios: String) -> String { n == 1 ? uno : varios }

struct LogoMark: View {
    var size: CGFloat = 24
    private let bars: [CGFloat] = [0.28, 0.5, 0.74, 0.46, 0.32]

    var body: some View {
        if let star = Brand.star {
            Image(nsImage: star).resizable().interpolation(.high).scaledToFit()
                .frame(width: size * 1.15, height: size * 1.15)
                .frame(width: size, height: size)
        } else {
            mark
        }
    }

    private var mark: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Theme.brand)
            .frame(width: size, height: size)
            .overlay(
                HStack(spacing: size * 0.075) {
                    ForEach(bars.indices, id: \.self) { i in
                        Capsule().fill(Color.white).frame(width: size * 0.075, height: size * bars[i])
                    }
                }
            )
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1) }
}

struct KeyCap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.06), radius: 0, y: 1)
    }
}

struct PageHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 27, weight: .bold)).kerning(-0.4).foregroundStyle(Theme.ink)
            if let subtitle {
                Text(subtitle).font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Columna centrada con scroll, igual en todas las pantallas.
struct Page<Content: View>: View {
    @ViewBuilder var content: Content
    @ObservedObject private var nav = Navigation.shared

    var body: some View {
        // En el modo captura se dibuja sin scroll: macOS no captura el contenido de las zonas con scroll.
        if nav.snapshotMode {
            GeometryReader { geo in
                column.fixedSize(horizontal: false, vertical: true).frame(width: geo.size.width)
                    .offset(y: -(ProcessInfo.processInfo.environment["SUSURRO_SHOT_OFFSET"].flatMap(Double.init) ?? 0))
            }
            .clipped()
        } else {
            ScrollView { column }
        }
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 26) { content }
            .padding(.horizontal, 48).padding(.top, 54).padding(.bottom, 40)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.muted)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, tint: tint)
    }

    /// Un botón desactivado se ve apagado (si no, parece que se puede pulsar). Rectángulo de esquinas
    /// suaves (7 pt), no cápsula, y sin brillo: se aclara un poco al pasar el mouse y al presionarlo.
    /// Mide lo mismo que el secundario (unos 28 pt): el principal se distingue solo por el relleno.
    private struct StyledLabel: View {
        let configuration: Configuration
        let tint: Color?
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(tint == nil ? Theme.onButton : .white)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.map { AnyShapeStyle($0) } ?? Theme.buttonFill))
                .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.85 : hovering ? 0.92 : 1)
                .onHover { hovering = $0 }
        }
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    /// Misma forma y medida que el principal (rectángulo de 7 pt, unos 28 pt de alto); al pasar el mouse
    /// toma el fondo de hover.
    private struct StyledLabel: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 14).padding(.vertical, 6)
                // Si vuelve a ser cápsula, que sea `.circular`: la continua (la de serie) dibuja el borde con dos
                // rayitas sueltas a los lados al capturar la ventana (--screenshots), y esas imágenes van a la web.
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(configuration.isPressed || (hovering && enabled) ? Theme.hover : Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .opacity(enabled ? 1 : 0.45)
                .onHover { hovering = $0 }
        }
    }
}

/// Para descartar o deshacer junto a un botón principal («Ignorar», «Desconectar todas»): solo texto en gris,
/// sin fondo ni borde, que pasa a tinta al pasar el mouse. Misma letra y alto que los otros dos estilos.
struct TertiaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle((hovering && enabled) || configuration.isPressed ? Theme.ink : Theme.muted)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.45)
                .onHover { hovering = $0 }
        }
    }
}

struct StatusDot: View {
    let color: Color
    var body: some View { Circle().fill(color).frame(width: 7, height: 7) }
}

/// Punto rojo que late mientras graba. Con Reducir movimiento se queda fijo.
struct PulsingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle().fill(Theme.red).frame(width: 8, height: 8)
            .opacity(dim ? 0.3 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = !reduceMotion }
            .onChange(of: reduceMotion) { _, still in   // si cambias Reducir movimiento con la app abierta
                var quiet = Transaction(); quiet.disablesAnimations = true
                withTransaction(quiet) { dim = !still }
            }
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            Paster.copy(text)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(copied ? Theme.green : Theme.muted)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copiar")
        .accessibilityLabel(copied ? "Copiado" : "Copiar")   // es solo un ícono: VoiceOver no sabría qué hace
    }
}

struct SpeakerChip: View {
    let speaker: String

    var body: some View {
        let color = speaker == "Yo" ? Theme.ink : Theme.muted
        Text(speaker)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
    }
}
