import AppKit
import CoreGraphics

// Dos motivos propios de la guía, en el mismo motor que el arte de la web:
// · star: la estrella de Susurro hecha de «píxeles» cuadrados, con 0, 1 y * en los bordes. Se arma sola y se
//   enciende en verde mientras presionas fn (level = 1).
// · swallows: golondrinas de puntos tramados que vuelan en círculo alrededor del rectángulo vivo.

extension Ascii {
    static let BROTE: UInt32 = 0xC1DBAD

    // MARK: star — la estrella de la marca, en cuadritos
    final class Star: Sketch {
        static let BITS = u("01*")
        let mask: [Double], gw: Int, gh: Int, col0: Int, row0: Int
        var born = -1.0
        var lit = 0.0

        override init(_ L: Layer) {
            // Arriba del rectángulo vivo (que va abajo en ese paso): centrada, del tamaño que quepa.
            let side = min(L.w * 0.66, L.h * 0.46)
            let cx = L.w / 2, cy = L.h * 0.33
            gw = max(4, Int(side / L.cw)); gh = max(4, Int(side / L.ch))
            col0 = Int(((cx - side / 2) / L.cw).rounded()); row0 = Int(((cy - side / 2) / L.ch).rounded())
            mask = Star.rasterize(gw, gh)
            super.init(L)
        }

        /// La estrella de Resources/Marca, reducida a una celda por píxel (0…1 de cobertura).
        static func rasterize(_ w: Int, _ h: Int) -> [Double] {
            var out = [Double](repeating: 0, count: w * h)
            guard let image = Brand.starTight ?? Brand.star,
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return out }
            let scale = min(Double(w) / Double(cg.width), Double(h) / Double(cg.height))
            let dw = Double(cg.width) * scale, dh = Double(cg.height) * scale
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: (Double(w) - dw) / 2, y: (Double(h) - dh) / 2, width: dw, height: dh))
            guard let data = ctx.data else { return out }
            let px = data.bindMemory(to: UInt8.self, capacity: w * h)
            for y in 0..<h {
                for x in 0..<w { out[(h - 1 - y) * w + x] = Double(px[y * w + x]) / 255 }   // CG va de abajo arriba
            }
            return out
        }

        @inline(__always) private func m(_ x: Int, _ y: Int) -> Double {
            x < 0 || y < 0 || x >= gw || y >= gh ? 0 : mask[y * gw + x]
        }

        override func frame(_ t: Double, _ dt: Double) {
            if born < 0 { born = t }
            let target = clamp(level)
            lit = dt == 0 ? target : lit + (target - lit) * (1 - exp(-dt / 0.12))
            let age = dt == 0 ? 99 : t - born
            let color = lit > 0.5 ? BROTE : LINO
            for y in 0..<gh {
                for x in 0..<gw {
                    let a = m(x, y)
                    if a < 0.2 { continue }
                    // Se arma: cada cuadrito aparece en su momento (en menos de un segundo y medio).
                    if age < 0.2 + 1.2 * hash(x, y &+ 7) { continue }
                    let edge = a < 0.7 || m(x - 1, y) < 0.2 || m(x + 1, y) < 0.2 || m(x, y - 1) < 0.2 || m(x, y + 1) < 0.2
                    let shimmer = 0.06 * sin(t * 2.2 + Double(x) * 0.31 + Double(y) * 0.17)
                    let alpha = 0.5 + 0.45 * lit + shimmer
                    if edge {
                        let k = Int(t * 3 + 7 * hash(x, y))
                        L.cell(col0 + x, row0 + y, pick(Star.BITS, x, y, k), color, alpha * 0.95)
                    } else {
                        L.box(col0 + x, row0 + y, color, alpha)
                    }
                }
            }
            // Unos bits sueltos alrededor, como datos que se acomodan.
            for i in 0..<14 {
                let a = Double(i) / 14 * TAU + t * 0.12
                let r = Double(max(gw, gh)) * (0.62 + 0.08 * sin(t * 0.7 + Double(i)))
                let cx = Double(col0) + Double(gw) / 2 + cos(a) * r
                let cy = Double(row0) + Double(gh) / 2 + sin(a) * r * 0.9
                let k = Int(t * 2 + Double(i) * 3)
                L.cell(cx, cy, pick(Star.BITS, i, 3, k), color, 0.28 + 0.3 * lit)
            }
        }
    }

    // MARK: swallows — golondrinas de puntos en molinete alrededor del rectángulo vivo
    final class Swallows: Sketch {
        let R: Raster
        override init(_ L: Layer) { R = Raster(L); super.init(L) }

        /// Una golondrina: cuerpo fino, alas largas en media luna que aletean y cola en horqueta.
        private func bird(_ x: Double, _ y: Double, _ heading: Double, _ s: Double, _ flap: Double) {
            let dx = cos(heading), dy = sin(heading), nx = -dy, ny = dx
            func at(_ f: Double, _ side: Double) -> (Double, Double) { (x + dx * f * s + nx * side * s, y + dy * f * s + ny * side * s) }
            let head = at(0.45, 0), tail = at(-0.3, 0)
            R.cap(head.0, head.1, 0.08 * s, tail.0, tail.1, 0.06 * s, 0.95, 1)
            let span = 0.55 + 0.45 * flap
            for side in [-1.0, 1.0] {
                let root = at(0.12, side * 0.04), mid = at(0.22, side * 0.48 * span), tip = at(-0.18, side * 0.95 * span)
                R.cap(root.0, root.1, 0.16 * s, mid.0, mid.1, 0.1 * s, 0.85, 1)
                R.cap(mid.0, mid.1, 0.1 * s, tip.0, tip.1, 0.012 * s, 0.68, 1)
                let fork = at(-0.78, side * 0.2)
                R.cap(tail.0, tail.1, 0.05 * s, fork.0, fork.1, 0.008 * s, 0.62, 1)
            }
        }

        override func frame(_ t: Double, _ dt: Double) {
            R.clear()
            let center: (Double, Double) = {
                if let r = L.avoid.first { return (Double(r.midX), Double(r.midY)) }
                return (L.w / 2, L.h * 0.45)
            }()
            let rx = L.w * 0.4, ry = L.h * 0.36
            let size = clamp(min(L.w, L.h) * 0.2, 40, 90)
            for i in 0..<4 {
                let di = Double(i)
                let phase = t * 0.16 + di * TAU / 4 + 0.35
                let wob = 1 + 0.05 * sin(t * 0.8 + di * 1.3)
                let x = center.0 + cos(phase) * rx * wob, y = center.1 + sin(phase) * ry * wob
                let heading = phase + .pi / 2 + 0.25 + 0.12 * sin(t * 1.1 + di)
                let flap = 0.5 + 0.5 * sin(t * (5.5 + di * 0.7) + di * 1.7)
                bird(x, y, heading, size * (0.85 + 0.15 * hash(i, 4)), flap)
            }
            R.each { x, y, tone, _ in
                if tone >= BAYER[(x & 3) + (y & 3) * 4] * 0.85 { L.dot(x, y, LINO, 0.82, 0.6) }
            }
        }
    }

    // MARK: bloom — flores de puntos que se abren mientras baja la IA
    final class Bloom: Sketch {
        static let LIMA: UInt32 = 0xE4EE86
        struct Flower { let fx: Double, fy: Double, len: Double, base: Double, petals: Int, seed: Int }
        let R: Raster, flowers: [Flower]
        var shown = 0.0

        override init(_ L: Layer) {
            R = Raster(L)
            let s = min(L.w, L.h * 0.8)
            flowers = [
                Flower(fx: 0.68, fy: 0.17, len: s * 0.25, base: 0.52, petals: 22, seed: 1),
                Flower(fx: 0.25, fy: 0.80, len: s * 0.21, base: 0.36, petals: 20, seed: 2),
                Flower(fx: 0.85, fy: 0.93, len: s * 0.14, base: 0.70, petals: 16, seed: 3),
            ]
            super.init(L)
        }

        private func stroke(_ pts: [(Double, Double)], _ r0: Double, _ r1: Double, _ tone: Double, _ m: UInt8) {
            guard pts.count > 1 else { return }
            for i in 0..<(pts.count - 1) {
                let a = Double(i) / Double(pts.count - 1), b = Double(i + 1) / Double(pts.count - 1)
                R.cap(pts[i].0, pts[i].1, r0 + (r1 - r0) * a, pts[i + 1].0, pts[i + 1].1, r0 + (r1 - r0) * b, tone, m)
            }
        }

        override func frame(_ t: Double, _ dt: Double) {
            if dt == 0 { shown = progress } else { shown += (progress - shown) * (1 - exp(-dt / 1.2)) }
            let open = 0.7 + 0.3 * clamp(shown)
            R.clear()
            for f in flowers {
                let sway = sin(t * 0.55 + Double(f.seed) * 2.1)
                let hx = L.w * f.fx + sway * 5, hy = L.h * f.fy + sway * 1.5
                // Tallo: curva suave desde abajo hasta la flor, con una hoja.
                let bx = L.w * f.base, by = L.h + 12
                let cx = (bx + hx) / 2 + (hx > bx ? -1 : 1) * L.w * 0.12, cy = (by + hy) / 2
                var stem: [(Double, Double)] = []
                for k in 0...16 {
                    let u = Double(k) / 16, v = 1 - u
                    stem.append((v * v * bx + 2 * v * u * cx + u * u * hx, v * v * by + 2 * v * u * cy + u * u * hy))
                }
                stroke(stem, 2.6, 1.6, 0.78, 1)
                let leafAt = stem[6], dir = hx > bx ? 1.0 : -1.0
                stroke([leafAt, (leafAt.0 + dir * f.len * 0.35, leafAt.1 - f.len * 0.12),
                        (leafAt.0 + dir * f.len * 0.62, leafAt.1 - f.len * 0.38)], 2.2, 0.4, 0.62, 1)
                // Cabeza: pétalos finos que se curvan, y una corona interior en lima.
                let spin = Double(f.seed) * 0.7 + t * 0.02
                for i in 0..<f.petals {
                    let a = Double(i) / Double(f.petals) * TAU + spin
                    let lp = f.len * open * (0.72 + 0.28 * hash(i, f.seed)) * (1 + 0.04 * sin(t * 1.3 + Double(i)))
                    let curl = (hash(i, f.seed &+ 9) > 0.5 ? 1.0 : -1.0) * 0.45
                    var pts: [(Double, Double)] = []
                    for k in 0...4 {
                        let u = Double(k) / 4, rr = f.len * 0.12 + (lp - f.len * 0.12) * u, ang = a + curl * u * u
                        pts.append((hx + cos(ang) * rr, hy + sin(ang) * rr * 0.78))
                    }
                    stroke(pts, 3.2, 0.9, 0.9, 1)
                    if i % 2 == 0 {
                        let li = lp * 0.48, ang = a + 0.2
                        stroke([(hx, hy), (hx + cos(ang) * li * 0.6, hy + sin(ang) * li * 0.5),
                                (hx + cos(ang + 0.15) * li, hy + sin(ang + 0.15) * li * 0.78)], 3.0, 1.0, 1, 2)
                    }
                }
                R.cap(hx, hy, f.len * 0.1, hx, hy, f.len * 0.1, 1, 2)
            }
            R.each { x, y, tone, m in
                if tone >= BAYER[(x & 3) + (y & 3) * 4] * 0.8 {
                    L.dot(x, y, m == 2 ? Bloom.LIMA : LINO, m == 2 ? 0.9 : 0.8, 0.62)
                }
            }
        }
    }

    // MARK: burst — un destello de puntos que estalla cuando sale tu primer dictado
    final class Burst: Sketch {
        /// Rayos: ángulo (radianes, 0 = derecha, + = abajo), largo relativo y grosor relativo.
        static let RAYS: [(Double, Double, Double)] = [
            (-2.25, 0.55, 0.8), (-0.95, 0.48, 0.75), (0.08, 1.0, 1.0), (0.55, 0.3, 0.55),
            (1.12, 0.95, 0.9), (2.2, 0.28, 0.5), (2.85, 0.5, 0.7), (-2.85, 0.36, 0.55),
        ]
        let R: Raster
        override init(_ L: Layer) { R = Raster(L); super.init(L) }

        override func frame(_ t: Double, _ dt: Double) {
            R.clear()
            let tt = tau(t, dt)
            // Antes de tu dictado: un destello quieto que respira. Al llegar: crece con un rebote y queda grande.
            let grow: Double = {
                guard tt >= 0 else { return 0.5 + 0.03 * sin(t * 1.6) }
                let k = clamp(tt / 0.9)
                return 0.5 + 0.5 * (1 - pow(1 - k, 3)) + 0.06 * sin(k * .pi) + 0.02 * sin(t * 1.6)
            }()
            let cx = L.w * 0.42, cy = L.h * 0.19
            let reach = min(L.w, L.h) * 0.62 * grow, core = min(L.w, L.h) * 0.06 * (0.8 + 0.2 * grow)
            let spin = t * 0.025
            for (i, ray) in Burst.RAYS.enumerated() {
                let a = ray.0 + spin, len = reach * ray.1, w = core * ray.2
                let ex = cx + cos(a) * len, ey = cy + sin(a) * len
                R.cap(cx, cy, w, ex, ey, 0.8, 0.92, 1)
                // Puntos sueltos al final del rayo, como en la estela.
                for k in 1...4 {
                    let d = len * (1 + 0.08 * Double(k)) + 3 * sin(t * 2 + Double(i * 3 + k))
                    if hash(i, k) < 0.35 { continue }
                    R.cap(cx + cos(a) * d, cy + sin(a) * d, 1.1, cx + cos(a) * d, cy + sin(a) * d, 1.1, 0.75, 2)
                }
            }
            R.cap(cx, cy, core * 1.25, cx, cy, core * 1.25, 1, 1)
            R.each { x, y, tone, m in
                if tone >= BAYER[(x & 3) + (y & 3) * 4] * 0.85 { L.dot(x, y, m == 2 ? MIEL : LINO, 0.85, 0.58) }
            }
        }
    }
}
