// Genera Resources/AppIcon.icns: la estrella naranja con la «s», en un cuadrado gris claro.
// Usa las piezas del logo en Resources/Marca. Uso: swift scripts/make-icon.swift Resources/AppIcon.icns
import AppKit

let marca = URL(fileURLWithPath: "Resources/Marca")
let star = NSImage(contentsOf: marca.appendingPathComponent("estrella.png"))!
let letter = NSImage(contentsOf: marca.appendingPathComponent("letra-s.png"))!
let cream = NSColor(srgbRed: 0xF0 / 255.0, green: 0xEF / 255.0, blue: 0xEF / 255.0, alpha: 1)   // gris claro

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let s = CGFloat(px) / 1024
    let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 24 * s
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.set()
    cream.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    shape.addClip()
    func draw(_ image: NSImage, _ scale: CGFloat) {
        let side = body.width * scale
        image.draw(in: NSRect(x: body.midX - side / 2, y: body.midY - side / 2, width: side, height: side))
    }
    draw(star, 1.0)
    // Un borde del color del fondo alrededor de la «s», para que la estrella no la cruce (y no parezca un «$»).
    let halo = NSImage(size: letter.size, flipped: false) { rect in
        letter.draw(in: rect)
        cream.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    let side = body.width * 0.62, r = 9 * s
    for i in 0..<36 {
        let a = CGFloat(i) / 36 * 2 * .pi
        halo.draw(in: NSRect(x: body.midX - side / 2 + cos(a) * r, y: body.midY - side / 2 + sin(a) * r,
                             width: side, height: side))
    }
    draw(letter, 0.62)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments[1]
let iconset = URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out]
try! p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print("icono listo: \(out)")
