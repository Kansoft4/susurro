// Genera Resources/AppIcon.icns: degradado índigo→violeta con una onda de voz blanca.
import AppKit

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let rect = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: rect, xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(colors: [NSColor(red: 0.12, green: 0.10, blue: 0.33, alpha: 1),
                        NSColor(red: 0.45, green: 0.25, blue: 0.85, alpha: 1),
                        NSColor(red: 0.93, green: 0.45, blue: 0.62, alpha: 1)])!
        .draw(in: shape, angle: -55)
    NSColor.white.withAlphaComponent(0.10).setStroke()
    shape.lineWidth = 4 * s
    shape.stroke()
    let heights: [CGFloat] = [150, 280, 420, 300, 190, 330, 160]
    let barW: CGFloat = 52 * s, gap: CGFloat = 34 * s
    let total = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
    var x = 512 * s - total / 2
    NSColor.white.setFill()
    for h in heights {
        let hh = h * s
        NSBezierPath(roundedRect: NSRect(x: x, y: 512 * s - hh / 2, width: barW, height: hh),
                     xRadius: barW / 2, yRadius: barW / 2).fill()
        x += barW + gap
    }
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
