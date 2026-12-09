// Genera el fondo del DMG (640×400 pt, 1x y 2x) con la marca, la flecha hacia Aplicaciones
// y cómo abrir la app la primera vez. Uso: swift scripts/make-dmg-background.swift <carpeta-salida>
import AppKit

let W: CGFloat = 640, H: CGFloat = 400
let ink = NSColor(srgbRed: 0x1B / 255.0, green: 0x21 / 255.0, blue: 0x1D / 255.0, alpha: 1)   // Turba #1B211D
let marca = URL(fileURLWithPath: "Resources/Marca")

/// Una pieza del logo sin su margen transparente.
func trimmed(_ file: String) -> NSImage? {
    guard let image = NSImage(contentsOf: marca.appendingPathComponent(file)),
          let rep = image.representations.first as? NSBitmapImageRep, let cg = rep.cgImage else { return nil }
    var minX = rep.pixelsWide, minY = rep.pixelsHigh, maxX = -1, maxY = -1
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.03 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX, let crop = cg.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    else { return image }
    return NSImage(cgImage: crop, size: NSSize(width: crop.width, height: crop.height))
}

let logoStar = trimmed("estrella.png"), logoWords = trimmed("letras.png")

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

    // Fondo Lino (#F3EFE2), un poco más claro arriba.
    NSGradient(colors: [color(0xF7F4EB), color(0xEDE8D9)])!
        .draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -90)

    // Logo: «susurro» en Turba y la estrella Verde hoja a la derecha, al 80 % de la altura (como en el logo).
    if let star = logoStar, let words = logoWords {
        let h: CGFloat = 26, gap = h * 0.36, starH = h * 0.80
        let wordsW = h * words.size.width / words.size.height
        let starW = starH * star.size.width / star.size.height
        let x0 = W / 2 - (wordsW + gap + starW) / 2, y0 = H - 54 - h / 2
        words.draw(in: NSRect(x: x0, y: y0, width: wordsW, height: h))
        star.draw(in: NSRect(x: x0 + wordsW + gap, y: y0 + (h - starH) / 2 + h * 0.02, width: starW, height: starH))
    }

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
    _ = text("Requiere Mac con Apple Silicon y macOS 14.2 o posterior  ·  Al abrirla, Susurro configura todo en un clic",
             centerX: W / 2, top: 335, font: font(11, .regular), color: ink.withAlphaComponent(0.68))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try! render(scale: 1).write(to: out.appendingPathComponent("fondo.png"))
try! render(scale: 2).write(to: out.appendingPathComponent("fondo@2x.png"))
print("fondo listo en \(out.path)")
