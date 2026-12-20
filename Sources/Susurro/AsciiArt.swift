// Arte ASCII animado de la web de Susurro (dist/ascii.js), portado a SwiftUI nativo.
// Las figuras grandes se dibujan como cápsulas en un lienzo de media celda y se convierten
// en letras, puntos tramados o punto de cruz según su tono. Cada capa respeta las zonas de
// texto (`avoid`): nada se pinta sobre las palabras, el arte se desvanece al acercarse.
// Dibujo por lotes con CoreGraphics: un color por cubo, rellenos con fill([CGRect]) y
// glifos con CTFontDrawGlyphs. Tope de 25 fps; pausa fuera de vista; con Reducir
// movimiento queda un fotograma fijo (t = 7,3, dt = 0), como still() en la web.
// Los motivos están en AsciiMotifs.swift.

import AppKit
import CoreText
import SwiftUI

enum AsciiMotif: String, CaseIterable { case flow, pond, dawn, duet, hummer, gallop, lake, star, swallows, bloom, burst }

struct AsciiArt: View {
    let motif: AsciiMotif
    /// Rects in this view's local coordinates where nothing may be drawn (the slide's text). flow uses avoid.first as the obstacle the word stream goes around.
    var avoid: [CGRect] = []
    /// 0...1. dawn: sun height follows the AI model download progress.
    var progress: Double = 0
    /// Increment to fire the motif's arrival/celebration: duet = the two cross-stitch birds fly in and start singing; hummer = the hummingbird comes to rest; gallop = the letter horses gallop in; lake = the V flock crosses. 0 = not fired yet (duet: branch without birds; gallop: only grass and drizzle; hummer: hummingbird visiting flowers; lake: lake without the flock).
    var trigger: Int = 0
    /// 0...1 live voice level. pond: open a new ripple ring when level crosses ~0.12 (at most one per 0.35 s), besides the slow periodic rings.
    var level: Double = 0
    /// Dark ink (turba) for light backgrounds instead of the default light inks.
    var onLight: Bool = false
    /// False pauses the clock (slide not active).
    var running: Bool = true
    /// Static switch for screenshots: when true every AsciiArt draws one frozen final frame (t = 7.3, dt = 0: birds perched, horses arrived, flock mid-crossing, sun at progress).
    static var freeze = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = Ascii.Model()
    @State private var windowVisible = true

    var body: some View {
        let freeze = AsciiArt.freeze
        let still = reduceMotion || freeze
        let paused = still || !running || !windowVisible
        TimelineView(.animation(minimumInterval: 1.0 / 25, paused: paused)) { timeline in
            Canvas { context, size in
                let input = Ascii.Input(motif: motif, avoid: avoid, progress: progress, trigger: trigger,
                                        level: level, onLight: onLight)
                model.render(context, size: size, date: timeline.date, input: input,
                             still: still, forceArrive: freeze, advance: !paused)
            }
        }
        .background(Ascii.WindowWatcher { visible in
            if windowVisible != visible { windowVisible = visible }
        })
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

enum Ascii {
    // MARK: Tintas (rgb empaquetado 0xRRGGBB), las mismas de ascii.js y pradera.css
    static let LINO: UInt32 = 0xF3EFE2, TURBA: UInt32 = 0x1B211D, MUSGO: UInt32 = 0x354638
    static let LIQUEN: UInt32 = 0xA5AC91, ARCILLA: UInt32 = 0x915B46, HOJA: UInt32 = 0x2D875B
    static let MIEL: UInt32 = 0xFFDB96, TRIGO: UInt32 = 0xD9C7A2, CACAO: UInt32 = 0x634632
    /// Cuánto más fuerte va la tinta que en la web (las fotos de la guía son más claras que sus fondos).
    static let boost = 1.4
    static let OCRE: UInt32 = 0x774A30, NARANJA: UInt32 = 0xFE9104
    static let PETALO: UInt32 = 0xE2A080, MENTA: UInt32 = 0x96D6AC

    static let TAU = Double.pi * 2, DEG = Double.pi / 180
    static let GLYPHS = u("abcdefghijklmnopqrstuvwxyz0123456789#%&@$+=*")
    /// Matriz de tramado ordenado 4×4.
    static let BAYER: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 }

    static func u(_ s: String) -> [UInt16] { Array(s.utf16) }

    @inline(__always) static func clamp(_ v: Double, _ a: Double = 0, _ b: Double = 1) -> Double {
        v < a ? a : v > b ? b : v
    }
    @inline(__always) static func smooth(_ a: Double, _ b: Double, _ v: Double) -> Double {
        let x = clamp((v - a) / (b - a))
        return x * x * (3 - 2 * x)
    }
    /// Math.round de JS (redondeo hacia +∞ en las mitades).
    @inline(__always) static func jsRound(_ v: Double) -> Double { (v + 0.5).rounded(.down) }
    /// `v | 0` de JS: trunca a Int32 con desbordamiento (aquí, su patrón de bits).
    @inline(__always) static func i32(_ v: Double) -> UInt32 {
        guard v.isFinite else { return 0 }
        let t = v.rounded(.towardZero).truncatingRemainder(dividingBy: 4294967296)
        return UInt32(truncatingIfNeeded: Int64(t))
    }
    /// El hash de la web, bit a bit (Math.imul y >>> son aritmética módulo 2³²).
    @inline(__always) static func hashBits(_ a: UInt32, _ b: UInt32) -> Double {
        var n = a &* 374761393 &+ b &* 668265263
        n = (n ^ (n >> 13)) &* 1274126177
        return Double(n ^ (n >> 16)) / 4294967296
    }
    @inline(__always) static func hash(_ a: Int, _ b: Int) -> Double {
        hashBits(UInt32(truncatingIfNeeded: a), UInt32(truncatingIfNeeded: b))
    }
    @inline(__always) static func hash(_ a: Double, _ b: Double) -> Double { hashBits(i32(a), i32(b)) }
    static func noise(_ x: Double, _ seed: Int) -> Double {
        let i = x.rounded(.down), f = x - i, uu = f * f * (3 - 2 * f)
        let ii = Int(i)
        return hash(ii, seed) * (1 - uu) + hash(ii + 1, seed) * uu
    }
    /// Una letra del conjunto que cambia con el pulso k.
    @inline(__always) static func pick(_ set: [UInt16], _ x: Int, _ y: Int, _ k: Int) -> UInt16 {
        set[Int(hash(x * 131 + k * 17, y * 71 + k) * Double(set.count))]
    }

    // MARK: Opciones por motivo (tabla PLAN de la web)
    struct Options {
        var size: CGFloat
        var square = false
        var lh: CGFloat = 1.1
        var gap: Double = 26
        var floor: Double = 0
    }
    static func options(_ motif: AsciiMotif) -> Options {
        switch motif {
        case .flow: return Options(size: 13)
        case .pond: return Options(size: 10, lh: 1, gap: 30, floor: 0)   // web: floor .42; en la app el texto queda limpio
        case .dawn: return Options(size: 9, square: true)
        case .duet: return Options(size: 8, square: true)
        case .hummer: return Options(size: 9, square: true, gap: 12)
        case .gallop: return Options(size: 9, lh: 1)
        case .lake: return Options(size: 11)
        case .star: return Options(size: 13, square: true, gap: 14)
        case .swallows: return Options(size: 7, square: true, gap: 14)
        case .bloom: return Options(size: 7, square: true, gap: 16)
        case .burst: return Options(size: 7, square: true, gap: 16)
        }
    }

    // MARK: Capa: rejilla, primitivas y cubos de dibujo
    final class Layer {
        let w: Double, h: Double, cw: Double, ch: Double, cols: Int, rows: Int
        let avoid: [CGRect], gap: Double, floor: Double, onLight: Bool
        var alpha = 1.0
        private let font: CTFont
        private let baseline: Double
        private var glyphCache: [UInt16: CGGlyph] = [:]
        private var fillIndex: [UInt32: Int] = [:], fillKeys: [UInt32] = [], fillRects: [[CGRect]] = []
        private var glyphIndex: [UInt32: Int] = [:], glyphKeys: [UInt32] = []
        private var glyphIDs: [[CGGlyph]] = [], glyphPos: [[CGPoint]] = []
        private var colors: [UInt32: CGColor] = [:]

        init(size: CGSize, options o: Options, avoid: [CGRect], onLight: Bool) {
            w = Double(size.width); h = Double(size.height)
            font = NSFont.monospacedSystemFont(ofSize: o.size, weight: .regular) as CTFont
            var ch0: [UniChar] = [77], g: [CGGlyph] = [0]
            CTFontGetGlyphsForCharacters(font, &ch0, &g, 1)
            var adv = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &g, &adv, 1)
            cw = Double(adv.width > 0 ? adv.width : o.size * 0.6)
            ch = o.square ? cw : Double(o.size * o.lh)
            cols = Int((w / cw).rounded(.up)); rows = Int((h / ch).rounded(.down))
            // textBaseline 'top' de la web: la caja eme empieza en y; la base queda a ascent/(ascent+descent) de la eme.
            let asc = Double(CTFontGetAscent(font)), desc = Double(CTFontGetDescent(font))
            baseline = Double(o.size) * asc / max(asc + desc, 0.001)
            self.avoid = avoid.filter { $0.width > 2 && $0.height > 2 }
            gap = o.gap; floor = o.floor; self.onLight = onLight
        }

        /// 0 dentro de una zona de texto, 1 a más de `gap` píxeles; en medio, un fundido cuadrático.
        @inline(__always) func shade(_ px: Double, _ py: Double) -> Double {
            var f = 1.0
            for r in avoid {
                let rx = Double(r.minX), ry = Double(r.minY), rw = Double(r.width), rh = Double(r.height)
                let dx = px < rx ? rx - px : px > rx + rw ? px - rx - rw : 0
                let dy = py < ry ? ry - py : py > ry + rh ? py - ry - rh : 0
                let d = dx > dy ? dx + dy * 0.4 : dy + dx * 0.4
                if d >= gap { continue }
                let v = d / gap
                if v * v < f { f = v * v }
                if f <= floor { return floor }
            }
            return f
        }
        /// Sobre fondos claros las tintas claras pasan a sus pares oscuros (lino → turba, como el pie de la web).
        @inline(__always) private func ink(_ rgb: UInt32) -> UInt32 {
            guard onLight else { return rgb }
            switch rgb {
            case LINO: return TURBA
            case TURBA: return LINO
            case TRIGO: return OCRE
            case MIEL, PETALO: return ARCILLA
            case LIQUEN: return MUSGO
            case MENTA: return HOJA
            default: return rgb
            }
        }
        @inline(__always) private func key(_ rgb: UInt32, _ a: Double) -> UInt32 {
            // En la guía el arte va más presente que en la web: sobre fotos, la tinta de la web quedaba tenue.
            let step = UInt32(jsRound(clamp(a * Ascii.boost) * 25))
            return (ink(rgb) << 5) | step
        }
        private func glyph(_ c: UInt16) -> CGGlyph {
            if let g = glyphCache[c] { return g }
            var ch = c, g: CGGlyph = 0
            CTFontGetGlyphsForCharacters(font, &ch, &g, 1)
            glyphCache[c] = g
            return g
        }

        func put(_ x: Double, _ y: Double, _ text: [UInt16], _ rgb: UInt32, _ a0: Double) {
            var a = a0
            if !avoid.isEmpty { a *= shade(x + cw * Double(text.count) * 0.5, y + ch * 0.5) }
            if a < 0.03 { return }
            let k = key(rgb, a)
            var b: Int
            if let i = glyphIndex[k] { b = i } else {
                b = glyphKeys.count; glyphIndex[k] = b; glyphKeys.append(k); glyphIDs.append([]); glyphPos.append([])
            }
            for (i, c) in text.enumerated() where c != 32 {
                let g = glyph(c)
                if g == 0 { continue }
                glyphIDs[b].append(g)
                glyphPos[b].append(CGPoint(x: x + Double(i) * cw, y: -(y + baseline)))
            }
        }
        @inline(__always) func put(_ x: Double, _ y: Double, _ c: UInt16, _ rgb: UInt32, _ a: Double) {
            put(x, y, [c], rgb, a)
        }
        func cell(_ col: Double, _ row: Double, _ text: [UInt16], _ rgb: UInt32, _ a: Double) {
            put(col * cw, row * ch, text, rgb, a)
        }
        @inline(__always) func cell(_ col: Int, _ row: Int, _ c: UInt16, _ rgb: UInt32, _ a: Double) {
            put(Double(col) * cw, Double(row) * ch, [c], rgb, a)
        }
        @inline(__always) func cell(_ col: Double, _ row: Double, _ c: UInt16, _ rgb: UInt32, _ a: Double) {
            put(col * cw, row * ch, [c], rgb, a)
        }
        func fill(_ x: Double, _ y: Double, _ fw: Double, _ fh: Double, _ rgb: UInt32, _ a0: Double) {
            var a = a0
            if !avoid.isEmpty { a *= shade(x + fw * 0.5, y + fh * 0.5) }
            if a < 0.03 { return }
            let k = key(rgb, a)
            if let i = fillIndex[k] { fillRects[i].append(CGRect(x: x, y: y, width: fw, height: fh)); return }
            fillIndex[k] = fillKeys.count; fillKeys.append(k); fillRects.append([CGRect(x: x, y: y, width: fw, height: fh)])
        }
        /// Celda rellena: el «píxel» de fondo de las figuras hechas con cajas.
        @inline(__always) func box(_ col: Int, _ row: Int, _ rgb: UInt32, _ a: Double) {
            fill(Double(col) * cw + 0.5, Double(row) * ch + 0.5, cw - 1, ch - 1, rgb, a)
        }
        /// Punto cuadrado centrado en la celda: el grano de las figuras tramadas.
        @inline(__always) func dot(_ col: Int, _ row: Int, _ rgb: UInt32, _ a: Double, _ scale: Double = 0.64) {
            let s = cw * scale
            fill(Double(col) * cw + (cw - s) / 2, Double(row) * ch + (ch - s) / 2, s, s, rgb, a)
        }

        /// Primitivas del último fotograma (para medir).
        var counts: (fills: Int, glyphs: Int, fillBuckets: Int, glyphBuckets: Int) {
            (fillRects.reduce(0) { $0 + $1.count }, glyphIDs.reduce(0) { $0 + $1.count },
             fillRects.filter { !$0.isEmpty }.count, glyphIDs.filter { !$0.isEmpty }.count)
        }
        func clear() {
            for i in fillRects.indices { fillRects[i].removeAll(keepingCapacity: true) }
            for i in glyphIDs.indices {
                glyphIDs[i].removeAll(keepingCapacity: true); glyphPos[i].removeAll(keepingCapacity: true)
            }
            alpha = 1
        }
        private func color(_ k: UInt32) -> CGColor {
            if let c = colors[k] { return c }
            let rgb = k >> 5, a = CGFloat(k & 31) / 25
            let c = CGColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                            blue: CGFloat(rgb & 255) / 255, alpha: a)
            colors[k] = c
            return c
        }
        /// Primero todos los rellenos y después todos los glifos, un color por cubo.
        func draw(in cg: CGContext) {
            guard alpha > 0 else { return }
            cg.saveGState()
            cg.setAlpha(CGFloat(alpha))
            for (i, k) in fillKeys.enumerated() where !fillRects[i].isEmpty {
                cg.setFillColor(color(k))
                // Un fill por rectángulo: con fill([CGRect]) CoreGraphics rasteriza la caja de todo el lote
                // (los koi de un mismo color cruzan todo el lienzo) y cuesta ~15 veces más.
                for r in fillRects[i] { cg.fill(r) }
            }
            // El contexto de Canvas tiene y hacia abajo: se invierte para que los glifos queden derechos
            // (las posiciones ya se guardaron con y negativa).
            cg.scaleBy(x: 1, y: -1)
            cg.textMatrix = .identity
            cg.setTextDrawingMode(.fill)
            for (i, k) in glyphKeys.enumerated() where !glyphIDs[i].isEmpty {
                cg.setFillColor(color(k))
                glyphIDs[i].withUnsafeBufferPointer { ids in
                    glyphPos[i].withUnsafeBufferPointer { pos in
                        CTFontDrawGlyphs(font, ids.baseAddress!, pos.baseAddress!, ids.count, cg)
                    }
                }
            }
            cg.restoreGState()
        }
    }

    // MARK: Lienzo de media celda (cápsulas → tono → celda)
    final class Raster {
        let W: Int, H: Int, k: Double, aspect: Double
        private var tone: [Float], mat: [UInt8]
        private var x0: Int, x1 = -1, y0: Int, y1 = -1

        init(_ L: Layer) {
            W = L.cols * 2; H = L.rows * 2; k = 2 / L.cw; aspect = L.ch / L.cw
            tone = [Float](repeating: 0, count: max(W * H, 1)); mat = [UInt8](repeating: 0, count: max(W * H, 1))
            x0 = W; y0 = H
        }
        func clear() {
            if x1 >= x0 {
                tone.withUnsafeMutableBufferPointer { t in
                    for j in y0...y1 { for i in x0...x1 { t[j * W + i] = 0 } }
                }
            }
            x0 = W; x1 = -1; y0 = H; y1 = -1
        }
        /// Cápsula afilada de (ax, ay, ar) a (bx, by, br) en píxeles; la última pintada gana.
        func cap(_ ax0: Double, _ ay0: Double, _ ar0: Double, _ bx0: Double, _ by0: Double, _ br0: Double,
                 _ t: Double, _ m: UInt8 = 1) {
            let ax = ax0 * k, ay = ay0 * k, bx = bx0 * k, by = by0 * k
            let ar = max(ar0 * k, 0.55), br = max(br0 * k, 0.55)
            let rm = max(ar, br)
            let fi0 = (min(ax, bx) - rm).rounded(.down), fi1 = (max(ax, bx) + rm).rounded(.up)
            let fj0 = ((min(ay, by) - rm) / aspect).rounded(.down), fj1 = ((max(ay, by) + rm) / aspect).rounded(.up)
            guard fi0.isFinite, fi1.isFinite, fj0.isFinite, fj1.isFinite else { return }
            let i0 = max(0, Int(max(fi0, -1e9))), i1 = min(W - 1, Int(min(fi1, 1e9)))
            let j0 = max(0, Int(max(fj0, -1e9))), j1 = min(H - 1, Int(min(fj1, 1e9)))
            if i1 < i0 || j1 < j0 { return }
            if i0 < x0 { x0 = i0 }; if i1 > x1 { x1 = i1 }; if j0 < y0 { y0 = j0 }; if j1 > y1 { y1 = j1 }
            let dx = bx - ax, dy = by - ay, l2v = dx * dx + dy * dy, l2 = l2v == 0 ? 1e-9 : l2v
            let tf = Float(t), W = self.W, aspect = self.aspect
            tone.withUnsafeMutableBufferPointer { tn in
                mat.withUnsafeMutableBufferPointer { mt in
                    for j in j0...j1 {
                        let py = (Double(j) + 0.5) * aspect - ay
                        for i in i0...i1 {
                            let px = Double(i) + 0.5 - ax
                            let uu = clamp((px * dx + py * dy) / l2)
                            let qx = px - uu * dx, qy = py - uu * dy, r = ar + (br - ar) * uu
                            if qx * qx + qy * qy <= r * r { tn[j * W + i] = tf; mt[j * W + i] = m }
                        }
                    }
                }
            }
        }
        /// Por celda sucia: tono medio de sus cuatro muestras y el material de la más intensa.
        func each(_ fn: (Int, Int, Double, UInt8) -> Void) {
            if x1 < x0 { return }
            let W = self.W
            tone.withUnsafeBufferPointer { tn in
                mat.withUnsafeBufferPointer { mt in
                    for y in (y0 >> 1)...(y1 >> 1) {
                        for x in (x0 >> 1)...(x1 >> 1) {
                            let o = y * 2 * W + x * 2
                            if o + W + 1 >= tn.count { continue }
                            let a = tn[o], b = tn[o + 1], c = tn[o + W], d = tn[o + W + 1], s = a + b + c + d
                            if s <= 0 { continue }
                            let top = max(a, b, c, d)
                            let mi = top == a ? o : top == b ? o + 1 : top == c ? o + W : o + W + 1
                            fn(x, y, Double(s) / 4, mt[mi])
                        }
                    }
                }
            }
        }
    }

    // MARK: Utilidades de fondo
    /// Textura dispersa de guiones y puntos que deriva despacio.
    static func drizzle(_ L: Layer, _ t: Double, _ rgb: UInt32, _ a: Double, _ density: Double) {
        let dash = u("-")[0], dotc = u(".")[0]
        for r in 0..<L.rows {
            let s = t * (0.4 + hash(r, 91) * 0.9) * (r % 2 != 0 ? 1 : -1)
            let fi0 = s.rounded(.down), f = s - fi0, i0 = Int(fi0)
            for c in -1...L.cols {
                let hv = hash(c + i0, r * 13 + 5)
                if hv < density {
                    L.put((Double(c) - f) * L.cw, Double(r) * L.ch, hv < density * 0.55 ? dash : dotc, rgb,
                          a * (0.5 + 0.5 * hash(c + i0, r)))
                }
            }
        }
    }

    /// Hierba que se mece: una fila base tupida, briznas más altas y, de vez en cuando, una flor.
    final class Thicket {
        struct Plant { let c: Int, flower: Bool, h: Int, head: [UInt16], ph: Double, tip: UInt16 }
        let L: Layer, plants: [Plant], stem: (UInt32, Double), blooms: [(UInt32, Double)]
        static let slash = u("/")[0], back = u("\\")[0], bar = u("|")[0]

        init(_ L: Layer, density: Double = 0.9, flowers: Double = 0.1, tall: Int = 6, stem: (UInt32, Double),
             blooms: [(UInt32, Double)], skip: ((Double) -> Bool)? = nil) {
            self.L = L; self.stem = stem; self.blooms = blooms
            let heads = u("*o@%&"), tips = u("',\"|")
            var list: [Plant] = []
            for c in 0..<L.cols {
                let r = hash(c, 21), v = hash(c, 22)
                if r > density || (skip?(Double(c) / Double(L.cols)) ?? false) { continue }
                let flower = hash(c, 26) < flowers && hash(c - 1, 26) >= flowers
                let h = flower ? 3 + Int(v * Double(tall - 2)) : v < 0.5 ? 1 : v < 0.85 ? 2 : 3
                let head = heads[Int(hash(c, 23) * 5)]
                list.append(Plant(c: c, flower: flower, h: h, head: flower && h > 3 ? u("(") + [head] + u(")") : [head],
                                  ph: hash(c, 24) * TAU, tip: tips[Int(hash(c, 25) * 4)]))
            }
            plants = list
        }
        func draw(_ t: Double) {
            let base = L.rows - 1
            for p in plants {
                let gust = 0.5 + 0.5 * sin(Double(p.c) * 0.07 - t * 0.9)
                var prev = 0
                for k in 0..<p.h {
                    let f = Double(k + 1) / Double(p.h)
                    let sway = (sin(t * 1.4 + p.ph) * 0.6 + 0.7) * gust * f * f * (p.flower ? 1.7 : 1.1)
                    let off = Int(jsRound(sway))
                    let top = k == p.h - 1
                    if top && p.flower {
                        let b = blooms[p.c % blooms.count]
                        L.cell(Double(p.c + off - (p.head.count > 1 ? 1 : 0)), Double(base - k), p.head, b.0, b.1)
                    } else {
                        let g = off > prev ? Thicket.slash : off < prev ? Thicket.back : top ? p.tip : Thicket.bar
                        L.cell(p.c + off, base - k, g, stem.0, stem.1)
                    }
                    prev = off
                }
            }
        }
    }

    // MARK: Escena base
    class Sketch {
        let L: Layer
        var progress = 0.0, level = 0.0
        /// Momento (reloj de la capa) en que se disparó la llegada; −1 = sin disparar.
        var start = -1.0
        /// La escena nació con el disparo ya hecho: se muestra en su estado final.
        var settled = false
        /// Captura fija (AsciiArt.freeze): estado final aunque no se haya disparado.
        var forceArrive = false
        var fired: Bool { settled || start >= 0 }

        init(_ L: Layer) { self.L = L }
        func frame(_ t: Double, _ dt: Double) {}
        func fire(at t: Double) { start = t; settled = false }
        func unfire() { start = -1; settled = false }
        /// Tiempo desde la llegada. dt = 0 es el fotograma fijo: estado final (99) si hubo disparo.
        func tau(_ t: Double, _ dt: Double) -> Double {
            if dt == 0 { return fired || forceArrive ? 99 : -1 }
            if settled { return 99 }
            return start < 0 ? -1 : t - start
        }
    }

    static func makeScene(_ motif: AsciiMotif, _ L: Layer) -> Sketch {
        switch motif {
        case .flow: return Flow(L)
        case .pond: return Pond(L)
        case .dawn: return Dawn(L)
        case .duet: return Duet(L)
        case .hummer: return Hummer(L)
        case .gallop: return Gallop(L)
        case .lake: return Lake(L)
        case .star: return Star(L)
        case .swallows: return Swallows(L)
        case .bloom: return Bloom(L)
        case .burst: return Burst(L)
        }
    }

    // MARK: Modelo: reloj, escena y entradas (fuera del body)
    struct Input {
        var motif: AsciiMotif
        var avoid: [CGRect] = []
        var progress = 0.0
        var trigger = 0
        var level = 0.0
        var onLight = false
    }

    final class Model {
        private(set) var layer: Layer?
        private(set) var scene: Sketch?
        private var built: (size: CGSize, motif: AsciiMotif, avoid: [CGRect], onLight: Bool)?
        private(set) var clock = 0.0
        private var lastDate: Date?
        private var lastTrigger = 0
        private var hasFrame = false

        init() {}

        /// Recrea la escena si cambia el tamaño (como measure() en la web) y aplica las entradas.
        func sync(size: CGSize, input: Input) {
            let changed = built.map {
                $0.size != size || $0.motif != input.motif || $0.avoid != input.avoid || $0.onLight != input.onLight
            } ?? true
            if changed {
                built = (size, input.motif, input.avoid, input.onLight)
                hasFrame = false
                if size.width >= 1, size.height >= 1 {
                    let L = Layer(size: size, options: options(input.motif), avoid: input.avoid, onLight: input.onLight)
                    let s = makeScene(input.motif, L)
                    s.progress = input.progress
                    s.settled = input.trigger > 0
                    layer = L; scene = s
                    if let d = s as? Dawn { d.shown = input.progress }
                } else { layer = nil; scene = nil }
                lastTrigger = input.trigger
            }
            guard let s = scene else { return }
            s.progress = input.progress
            s.level = input.level
            if input.trigger != lastTrigger {
                if input.trigger <= 0 { s.unfire() } else if input.trigger > lastTrigger { s.fire(at: clock) }
                lastTrigger = input.trigger
            }
        }
        /// Avanza el reloj dt segundos (tope .12) y compone un fotograma.
        func step(_ dt0: Double) {
            guard let L = layer, let s = scene else { return }
            let dt = min(max(dt0, 0.001), 0.12)
            clock += dt
            L.clear()
            s.forceArrive = false
            s.frame(clock, dt)
            hasFrame = true
        }
        /// Fotograma fijo (t = 7,3, dt = 0), como still() en la web.
        func still(forceArrive: Bool) {
            guard let L = layer, let s = scene else { return }
            L.clear()
            s.forceArrive = forceArrive
            s.frame(7.3, 0)
            hasFrame = true
        }
        func draw(in cg: CGContext) { layer?.draw(in: cg) }

        func render(_ context: GraphicsContext, size: CGSize, date: Date, input: Input,
                    still isStill: Bool, forceArrive: Bool, advance: Bool) {
            sync(size: size, input: input)
            if isStill {
                still(forceArrive: forceArrive)
                lastDate = nil
            } else if advance {
                if let last = lastDate {
                    let dt = date.timeIntervalSince(last)
                    if dt > 0.0005 { step(dt) } else if !hasFrame { step(1.0 / 25) }
                } else { step(1.0 / 25) }
                lastDate = date
            } else {
                // En pausa: se repite el último fotograma; al reanudar, el reloj sigue donde quedó.
                if !hasFrame { step(1.0 / 25) }
                lastDate = nil
            }
            context.withCGContext { cg in self.draw(in: cg) }
        }
    }

    // MARK: Visibilidad de la ventana (ocluida, minimizada o app oculta)
    struct WindowWatcher: NSViewRepresentable {
        var onChange: (Bool) -> Void
        func makeNSView(context: Context) -> WatchView {
            let v = WatchView()
            v.onChange = onChange
            return v
        }
        func updateNSView(_ v: WatchView, context: Context) { v.onChange = onChange }

        final class WatchView: NSView {
            var onChange: ((Bool) -> Void)?
            private var tokens: [NSObjectProtocol] = []
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                let nc = NotificationCenter.default
                tokens.forEach { nc.removeObserver($0) }
                tokens = []
                guard let window else { return }
                let handler: (Notification) -> Void = { [weak self] _ in self?.report() }
                tokens.append(nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                             queue: .main, using: handler))
                tokens.append(nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window,
                                             queue: .main, using: handler))
                tokens.append(nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window,
                                             queue: .main, using: handler))
                tokens.append(nc.addObserver(forName: NSApplication.didHideNotification, object: nil,
                                             queue: .main, using: handler))
                tokens.append(nc.addObserver(forName: NSApplication.didUnhideNotification, object: nil,
                                             queue: .main, using: handler))
                report()
            }
            private func report() {
                guard let window else { return }
                let visible = window.occlusionState.contains(.visible) && !window.isMiniaturized
                    && !(NSApp?.isHidden ?? false)
                DispatchQueue.main.async { [weak self] in self?.onChange?(visible) }
            }
            deinit { tokens.forEach { NotificationCenter.default.removeObserver($0) } }
        }
    }
}
