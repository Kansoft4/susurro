// Genera el fondo del DMG (640×400 pt, 1x y 2x) con la marca, la flecha hacia Aplicaciones
// y cómo abrir la app la primera vez. Uso: swift scripts/make-dmg-background.swift <carpeta-salida>
import AppKit

let W: CGFloat = 640, H: CGFloat = 400
let ink = NSColor(srgbRed: 0.12, green: 0.10, blue: 0.18, alpha: 1)

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

func font(_ size: CGFloat, _ weight: NSFont.Weight, serif: Bool = false) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    if serif, let d = base.fontDescriptor.withDesign(.serif) { return NSFont(descriptor: d, size: size) ?? base }
    return base
}

/// Dibuja texto centrado en x, con y medido desde arriba (como las posiciones de Finder).
func text(_ s: String, centerX: CGFloat, top: CGFloat, font f: NSFont, color c: NSColor) -> CGFloat {
    let attr = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c])
    let size = attr.size()
    attr.draw(at: NSPoint(x: centerX - size.width / 2, y: H - top - size.height))
    return size.width
}

func render(scale: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Fondo: degradado lavanda → rosa, tonos medios (se leen etiquetas claras y oscuras).
    NSGradient(colors: [color(0x958DBE), color(0xA48BB3), color(0xB58CA8)])!
        .draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -25)
    // Brillo suave arriba (se desvanece hacia abajo, sin bordes).
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.16), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: 0, y: H - 190, width: W, height: 190), angle: -90)

    // Logo + nombre.
    let title = NSAttributedString(string: "Susurro", attributes: [.font: font(26, .semibold, serif: true), .foregroundColor: ink])
    let tSize = title.size()
    let logo: CGFloat = 30, gap: CGFloat = 10
    let groupW = logo + gap + tSize.width
    let x0 = W / 2 - groupW / 2
    let logoRect = NSRect(x: x0, y: H - 38 - logo, width: logo, height: logo)
    NSGradient(colors: [color(0x2B2170), color(0x6D4AE0), color(0xEC7598)])!
        .draw(in: NSBezierPath(roundedRect: logoRect, xRadius: 8.5, yRadius: 8.5), angle: -45)
    let bars: [CGFloat] = [0.28, 0.5, 0.74, 0.46, 0.32]
    let barW = logo * 0.075, barGap = logo * 0.075
    var bx = logoRect.midX - (CGFloat(bars.count) * barW + CGFloat(bars.count - 1) * barGap) / 2
    NSColor.white.setFill()
    for b in bars {
        let h = logo * b
        NSBezierPath(roundedRect: NSRect(x: bx, y: logoRect.midY - h / 2, width: barW, height: h),
                     xRadius: barW / 2, yRadius: barW / 2).fill()
        bx += barW + barGap
    }
    title.draw(at: NSPoint(x: x0 + logo + gap, y: logoRect.midY - tSize.height / 2))

    _ = text("Arrastra Susurro a Aplicaciones", centerX: W / 2, top: 84, font: font(14, .medium), color: ink.withAlphaComponent(0.78))

    // Flecha entre los íconos (Susurro en x=170, Aplicaciones en x=470, y=200 desde arriba).
    let y = H - 200
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 250, y: y))
    arrow.line(to: NSPoint(x: 386, y: y))
    arrow.move(to: NSPoint(x: 376, y: y + 8))
    arrow.line(to: NSPoint(x: 388, y: y))
    arrow.line(to: NSPoint(x: 376, y: y - 8))
    arrow.lineWidth = 2.2
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    ink.withAlphaComponent(0.45).setStroke()
    arrow.stroke()

    // Primera vez y requisitos.
    _ = text("¿No abre la primera vez? Ajustes del Sistema › Privacidad y seguridad › «Abrir de todos modos».",
             centerX: W / 2, top: 314, font: font(11.5, .medium), color: ink.withAlphaComponent(0.82))
    _ = text("Requiere Mac con Apple Silicon y macOS 26  ·  IA opcional: Ollama + «ollama pull gemma3:4b»",
             centerX: W / 2, top: 335, font: font(11, .regular), color: ink.withAlphaComponent(0.68))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try! render(scale: 1).write(to: out.appendingPathComponent("fondo.png"))
try! render(scale: 2).write(to: out.appendingPathComponent("fondo@2x.png"))
print("fondo listo en \(out.path)")
