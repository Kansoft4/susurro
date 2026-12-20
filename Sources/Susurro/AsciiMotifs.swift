// Los siete motivos del onboarding, portados línea a línea de dist/ascii.js
// (mismas constantes, mismo hash, mismas cadenas de glifos). Las adaptaciones a las
// diapositivas (texto a la izquierda, fotos oscuras, disparos con `trigger`) van comentadas.

import Foundation

extension Ascii {
    private static let dash = u("-")[0], dotc = u(".")[0], tilde = u("~")[0], tick = u("'")[0]

    // MARK: flow — una corriente de palabras y motas que rodea el titular
    final class Flow: Sketch {
        static let WORDS = ("idea voz nota correo frase ritmo hola fluye susurro mensaje palabra pausa lista gracias "
            + "escribe dicta piensa respira claro brisa").split(separator: " ").map { u(String($0)) }
        static let MOTES = u(".'*")
        final class P {
            let dot: Bool
            var word: [UInt16] = [], x = 0.0, y = 0.0, speed = 0.0, depth = 0.0, ph = 0.0, trail: [Double] = []
            init(dot: Bool) { self.dot = dot }
        }
        let cx: Double, cy: Double, a: Double, b: Double
        var items: [P] = []
        var seed = 1

        override init(_ L: Layer) {
            // El óvalo rodea avoid.first (el titular); sin zonas, un óvalo centrado como en la web.
            let r = L.avoid.first.map { (Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)) }
                ?? (L.w * 0.3, L.h * 0.35, L.w * 0.4, L.h * 0.3)
            cx = r.0 + r.2 / 2; cy = r.1 + r.3 / 2; a = r.2 / 2 + 46; b = r.3 / 2 + 30
            super.init(L)
            let n = Int(jsRound(clamp(L.w * L.h / 19000, 14, 52))), dots = Int(jsRound(Double(n) * 1.7))
            items = (0..<(n + dots)).map { i in
                let p = P(dot: i >= n)
                spawn(p, true)
                return p
            }
        }
        private func rnd() -> Double { defer { seed += 1 }; return hash(seed, 77) }
        private func outside(_ p: P) {
            let X = (p.x - cx) / a
            var Y = (p.y - cy) / b
            if Y == 0 || Y.isNaN { Y = 0.01 }
            let d = (X * X + Y * Y).squareRoot()
            if d < 1.04 { let k = 1.04 / d; p.x = cx + X * k * a; p.y = cy + Y * k * b }
        }
        private func spawn(_ p: P, _ fresh: Bool) {
            p.word = p.dot ? [Flow.MOTES[Int(rnd() * 3)]] : Flow.WORDS[Int(rnd() * Double(Flow.WORDS.count))]
            p.x = fresh ? rnd() * L.w : -30 - rnd() * 160
            p.y = (0.04 + 0.92 * rnd()) * L.h
            p.speed = p.dot ? 46 + 30 * rnd() : 24 + 18 * rnd()
            p.depth = 0.45 + 0.55 * rnd(); p.ph = rnd() * TAU; p.trail = []
            outside(p)
        }
        override func frame(_ t: Double, _ dt: Double) {
            for p in items {
                // Flujo potencial alrededor de un óvalo: las líneas de corriente abrazan el titular.
                let X = (p.x - cx) / a, Y = (p.y - cy) / b, r2 = max(X * X + Y * Y, 1), r4 = r2 * r2
                let uu = 1 - (X * X - Y * Y) / r4
                var v = -2 * X * Y / r4
                if X < 0 && abs(Y) < 0.25 { v += (Y < 0 ? -0.5 : 0.5) * (1 - abs(Y) / 0.25) / r2 }
                p.x += p.speed * max(uu, 0.2) * dt
                p.y += p.speed * (v * b / a + 0.22 * sin(t * 0.5 + p.ph + p.x * 0.006)) * dt
                outside(p)
                if p.x > L.w + 40 + Double(p.word.count) * L.cw { spawn(p, false) }
                let edge = smooth(-20, 70, p.x) * (1 - smooth(L.w - 90, L.w + 10, p.x))
                p.trail.append(p.x); p.trail.append(p.y)
                if p.trail.count > 160 { p.trail.removeFirst(2) }
                let tr = p.trail
                if p.dot {
                    // Cada mota deja una estela: así se ve el dibujo de la corriente.
                    let glow = 0.5 * p.depth * edge
                    L.put(p.x, p.y, p.word, LINO, glow)
                    for k in 1...3 {
                        let i = tr.count - 2 - k * 10
                        if i >= 0 { L.put(tr[i], tr[i + 1], dotc, LINO, glow * (1 - Double(k) / 4)) }
                    }
                    continue
                }
                // La última letra va en cabeza para que la palabra se lea de izquierda a derecha.
                let tint = (0.34 + 0.46 * p.depth) * edge
                var k = tr.count - 2, gone = 0.0
                for j in stride(from: p.word.count - 1, through: 0, by: -1) {
                    let want = Double(p.word.count - 1 - j) * L.cw * 1.12
                    while k >= 2 && gone < want {
                        gone += hypot(tr[k] - tr[k - 2], tr[k + 1] - tr[k - 1]); k -= 2
                    }
                    L.put(gone < want ? tr[k] - (want - gone) : tr[k], tr[k + 1], p.word[j], LINO, tint)
                }
            }
        }
    }

    // MARK: pond — estanque: koi de celdas con letra, anillos de onda (también con la voz) y musgo
    final class Pond: Sketch {
        struct Koi { let id: Int, len: Double, a: Double, b: Double, p: Double, q: Double }
        static let PROF: [Double] = [0.55, 0.85, 1, 1.05, 1, 0.92, 0.8, 0.66, 0.5, 0.36, 0.24, 0.14]
        static let SPOT = u("8%S#"), SCALE = u("S%Xt:;o8")
        let R: Raster, school: [Koi], moss: Thicket
        // Anillos que abre la voz (además de los periódicos de la web).
        var voice: [(born: Double, x: Double, y: Double)] = []
        var prevLevel = 0.0, lastVoice = -9.0, voiceCount = 0
        let freeX0: Double

        override init(_ L: Layer) {
            R = Raster(L)
            school = (0..<(L.w < 700 ? 2 : 4)).map { i in
                let d = Double(i)
                return Koi(id: i, len: clamp(L.w * (0.27 - d * 0.045), 120 - d * 12, 320 - d * 50),
                           a: 0.075 + d * 0.019, b: 0.058 + d * 0.015, p: d * 2.1 + 0.6, q: d * 1.3 + 2)
            }
            moss = Thicket(L, density: 0.75, flowers: 0.07, tall: 6, stem: (LINO, 0.26),
                           blooms: [(HOJA, 0.9), (LINO, 0.55)], skip: { $0 > 0.36 && $0 < 0.64 })
            let right = L.avoid.map { Double($0.maxX) }.max() ?? 0
            freeX0 = right < L.w * 0.7 ? max(L.w * 0.1, right + 60) : L.w * 0.1
            super.init(L)
        }
        private func at(_ k: Koi, _ t: Double) -> (Double, Double) {
            (L.w * (0.5 + 0.46 * sin(k.a * t + k.p) + 0.07 * sin(k.a * 2.7 * t + k.q)),
             L.h * (0.5 + 0.43 * sin(k.b * t + k.q) + 0.06 * cos(k.b * 3.1 * t + k.p)))
        }
        private func koi(_ k: Koi, _ t: Double) {
            let (x0, y0) = at(k, t), (xb, yb) = at(k, t - 0.1)
            let v = max(14, hypot(x0 - xb, y0 - yb) / 0.1)
            let N = 12, seg = k.len / Double(N), rb = k.len * 0.085, beat = t * (2.4 + v * 0.025) + Double(k.id) * 2
            var pts: [Double] = []
            pts.reserveCapacity(36)
            for i in 0..<N {
                let ti = t - Double(i) * seg / v
                let (x, y) = at(k, ti), (xp, yp) = at(k, ti - 0.08)
                let th = atan2(y - yp, x - xp)
                let wig = rb * 0.8 * sin(beat - Double(i) * 0.55) * pow(Double(i) / Double(N - 1), 1.4)
                pts.append(x - sin(th) * wig); pts.append(y + cos(th) * wig); pts.append(th)
            }
            let fx = pts[6], fy = pts[7], fth = pts[8], flap = 0.3 * sin(t * 2.2 + Double(k.id))
            for s in [-1.0, 1.0] {   // aletas pectorales, hacia atrás y hacia fuera
                let a = fth + Double.pi - s * (1.05 + flap)
                let sx = fx - sin(fth) * s * rb * 0.7, sy = fy + cos(fth) * s * rb * 0.7
                R.cap(sx, sy, rb * 0.36, sx + cos(a) * rb * 2.3, sy + sin(a) * rb * 2.3, rb * 0.07, 0.3, 1)
            }
            let e = 3 * (N - 1), eth = pts[e + 2] + 0.5 * sin(beat - Double(N) * 0.55)
            for s in [-1.0, 1.0] {   // cola en dos lóbulos
                R.cap(pts[e], pts[e + 1], rb * 0.2, pts[e] - cos(eth + s * 0.5) * rb * 2.8,
                      pts[e + 1] - sin(eth + s * 0.5) * rb * 2.8, rb * 0.05, 0.3, 1)
            }
            for i in stride(from: N - 1, through: 1, by: -1) {   // cuerpo; algunas vértebras llevan mancha
                let spot = hash(i + k.id * 31, 44) > 0.64
                R.cap(pts[3 * i], pts[3 * i + 1], rb * Pond.PROF[i], pts[3 * i - 3], pts[3 * i - 2],
                      rb * Pond.PROF[i - 1], spot ? 0.95 : 0.55, spot ? 2 : 1)
            }
        }
        private func ring(_ cx: Double, _ cy: Double, _ uu: Double, _ turn: Double) {
            let rad = 8 + uu * 130
            let count = Int(jsRound(clamp(rad * 0.45, 8, 64)))
            for i in 0..<count {
                let a = Double(i) / Double(count) * TAU + turn
                L.put(cx + cos(a) * rad, cy + sin(a) * rad * 0.8, uu < 0.5 ? tilde : dash, LINO, 0.46 * (1 - uu))
            }
        }
        override func frame(_ t: Double, _ dt: Double) {
            let tick = t * 5
            drizzle(L, t, LINO, 0.2, 0.011)
            for j in 0..<3 {   // anillos de onda que se abren y se apagan
                let T = 9.0, ph = t / T + Double(j) / 3
                let uu = ph.truncatingRemainder(dividingBy: 1), n = Int(ph.rounded(.down))
                let cx = (0.1 + 0.8 * hash(n, 50 + j)) * L.w, cy = (0.1 + 0.8 * hash(n, 60 + j)) * L.h
                ring(cx, cy, uu, Double(n))
            }
            // La voz abre un anillo nuevo cuando el nivel cruza 0,12 (como mucho uno cada 0,35 s).
            if dt > 0 {
                if level >= 0.12 && prevLevel < 0.12 && t - lastVoice >= 0.35 {
                    voiceCount += 1; lastVoice = t
                    let x = freeX0 + (L.w * 0.92 - freeX0) * hash(voiceCount, 70)
                    voice.append((t, x, (0.15 + 0.7 * hash(voiceCount, 71)) * L.h))
                }
                prevLevel = level
            }
            voice.removeAll { t - $0.born > 3.2 }
            for (i, r) in voice.enumerated() { ring(r.x, r.y, max(0, t - r.born) / 3.2, Double(i)) }
            R.clear()
            for k in school { koi(k, t) }
            // Cada celda del koi es una caja clara con una letra oscura que va cambiando; las manchas, en naranja.
            R.each { x, y, tone, m in
                let k = Int((tick + hash(x, y) * 7).rounded(.down))
                if m == 2 {
                    L.box(x, y, NARANJA, 0.3 + 0.45 * tone); L.cell(x, y, pick(Pond.SPOT, x, y, k), TURBA, 0.85)
                } else {
                    L.box(x, y, LINO, 0.1 + 0.36 * tone); L.cell(x, y, pick(Pond.SCALE, x, y, k), TURBA, 0.35 + 0.5 * tone)
                }
            }
            moss.draw(t)
        }
    }

    // MARK: dawn — amanecer de puntos; la altura del sol sigue el progreso de la descarga
    final class Dawn: Sketch {
        let R: Raster, horizon: Double, rad: Double, sx: Double, limit: Int
        /// Progreso mostrado: se acerca despacio al real.
        var shown = 0.0
        static let CLOUD: [(Double, Double)] = [(-26, 11), (-8, 16), (12, 13), (30, 9)]

        override init(_ L: Layer) {
            R = Raster(L)
            horizon = L.h * 0.70                       // web: tope de la rejilla − 10
            rad = clamp(horizon * 0.46, 36, 110)
            sx = L.w * 0.74                            // web: .76w
            limit = Int((horizon / L.ch).rounded(.down))
            super.init(L)
        }
        private func disc(_ x: Double, _ y: Double, _ r: Double, _ tone: Double) { R.cap(x, y, r, x, y, r, tone, 1) }
        override func frame(_ t: Double, _ dt: Double) {
            if dt == 0 { shown = progress } else { shown += (progress - shown) * (1 - exp(-dt / 1.4)) }
            // web: sy = horizonte − rad·(.15 + .5·(.5 + .5·sin(.12t))). Aquí 0 = casi todo bajo el horizonte, 1 = alto.
            let p = clamp(shown)
            let sy = horizon - rad * (-0.5 + 1.6 * p) + sin(t * 0.12) * rad * 0.03
            R.clear()
            for i in 0..<16 {
                let a = Double(i) / 16 * TAU + t * 0.05, len = rad * (1.55 + 0.22 * sin(t * 0.9 + Double(i) * 1.7))
                let c = cos(a), s = sin(a)
                R.cap(sx + c * rad * 1.18, sy + s * rad * 1.18, rad * 0.05, sx + c * len, sy + s * len, 1, 0.5, 1)
            }
            disc(sx, sy, rad, 0.55); disc(sx, sy, rad * 0.72, 0.8); disc(sx, sy, rad * 0.42, 1)
            for i in 0..<2 {
                let di = Double(i)
                let cx = (t * (5 + di * 3) + di * L.w * 0.55).truncatingRemainder(dividingBy: L.w + 240) - 120
                let cy = horizon - rad * (1 + di * 0.55)
                for (dx, r) in Dawn.CLOUD { R.cap(cx + dx, cy, r, cx + dx, cy, r, 0.3, 2) }
                R.cap(cx - 40, cy + 8, 5, cx + 42, cy + 8, 5, 0.3, 2)
            }
            let limit = self.limit
            R.each { x, y, tone, m in
                if y < limit && tone >= BAYER[(x & 3) + (y & 3) * 4] * 0.92 {
                    L.dot(x, y, m == 2 ? LINO : MIEL, m == 2 ? 0.5 : 0.78, 0.66)
                }
            }
            for c in stride(from: 0, to: L.cols, by: 2) { L.dot(c, limit, TRIGO, 0.4, 0.5) }   // la línea del horizonte
        }
    }

    // MARK: duet — dos pájaros en punto de cruz llegan a la rama y cantan por turnos
    final class Duet: Sketch {
        static let ES = u("ñáéíóú¿¡"), EN = u("wkyhtsg&"), BIG = u("X")[0], SMALL = u("x")[0]
        struct Note { var x: Double, y: Double, vx: Double, ch: UInt16, es: Bool, age: Double, ph: Double }
        let R: Raster, S: Double, y: Double, perch: Double, xa: Double, xb: Double
        let FLIGHT = 1.9, TALK = 2.9
        var notes: [Note] = [], acc = 0.0, noteSeed = 0

        override init(_ L: Layer) {
            R = Raster(L)
            // La rama va en la franja libre a la derecha del texto (en la web: al pie de la tarjeta).
            let right = L.avoid.map { Double($0.maxX) }.max()
            var fx0 = right.map { $0 < L.w * 0.62 ? $0 + 40 : L.w * 0.08 } ?? L.w * 0.08
            let fx1 = L.w - 16
            if fx1 - fx0 < 110 { fx0 = L.w * 0.08 }
            let top = L.h * 0.30, bot = L.h * 0.64
            let S = min(clamp((bot - top - 4) / 1.24, 18, 84), max(18, (fx1 - fx0) / 5.8))
            let y = bot - 5 - 0.62 * S, mid = (fx0 + fx1) / 2
            self.S = S; self.y = y; perch = y + 0.58 * S
            xa = mid - S * 1.7; xb = mid + S * 1.7
            super.init(L)
        }
        private func perched(_ x: Double, _ y: Double, _ s: Double, _ dir: Double, _ open: Bool) {
            func X(_ v: Double) -> Double { x + dir * v * s }
            func Y(_ v: Double) -> Double { y + v * s }
            R.cap(X(-0.4), Y(0.24), 0.08 * s, X(-1), Y(0.66), 0.045 * s, 0.9, 1)        // cola larga
            R.cap(X(0), Y(0.36), 0.028 * s, X(0), Y(0.57), 0.028 * s, 0.9, 1)           // pata
            R.cap(X(-0.22), Y(0.13), 0.25 * s, X(0.08), Y(0), 0.22 * s, 0.5, 1)         // cuerpo
            R.cap(X(0.12), Y(-0.12), 0.15 * s, X(0.3), Y(-0.33), 0.13 * s, 0.5, 1)      // cuello
            R.cap(X(-0.02), Y(0.02), 0.14 * s, X(-0.5), Y(0.32), 0.05 * s, 1, 1)        // ala
            R.cap(X(0.33), Y(-0.37), 0.155 * s, X(0.33), Y(-0.37), 0.155 * s, 0.72, 1)  // cabeza
            R.cap(X(0.26), Y(-0.47), 0.09 * s, X(0.36), Y(-0.5), 0.07 * s, 1, 1)        // capucha
            R.cap(X(0.39), Y(-0.38), 0.038 * s, X(0.39), Y(-0.38), 0.038 * s, 0, 0)     // ojo
            if open {
                R.cap(X(0.46), Y(-0.4), 0.045 * s, X(0.74), Y(-0.5), 0.012 * s, 1, 2)
                R.cap(X(0.46), Y(-0.34), 0.045 * s, X(0.72), Y(-0.24), 0.012 * s, 1, 2)
            } else { R.cap(X(0.46), Y(-0.38), 0.055 * s, X(0.78), Y(-0.34), 0.012 * s, 1, 2) }
        }
        private func flying(_ x: Double, _ y: Double, _ s: Double, _ dir: Double, _ flap: Double) {
            func X(_ v: Double) -> Double { x + dir * v * s }
            func Y(_ v: Double) -> Double { y + v * s }
            let wy = -0.05 - 0.72 * flap
            R.cap(X(-0.35), Y(0.06), 0.08 * s, X(-0.95), Y(0.16), 0.05 * s, 0.9, 1)     // cola tendida
            R.cap(X(-0.25), Y(0.04), 0.2 * s, X(0.2), Y(-0.04), 0.19 * s, 0.5, 1)       // cuerpo
            R.cap(X(0.22), Y(-0.08), 0.13 * s, X(0.42), Y(-0.16), 0.12 * s, 0.5, 1)     // cuello
            R.cap(X(0.46), Y(-0.19), 0.14 * s, X(0.46), Y(-0.19), 0.14 * s, 0.72, 1)    // cabeza
            R.cap(X(0.4), Y(-0.28), 0.08 * s, X(0.5), Y(-0.3), 0.06 * s, 1, 1)          // capucha
            R.cap(X(0.52), Y(-0.2), 0.035 * s, X(0.52), Y(-0.2), 0.035 * s, 0, 0)       // ojo
            R.cap(X(0.58), Y(-0.18), 0.05 * s, X(0.88), Y(-0.13), 0.012 * s, 1, 2)      // pico
            R.cap(X(0.02), Y(-0.04), 0.16 * s, X(-0.18), Y(wy * 0.55), 0.13 * s, 1, 1)  // ala que sube y baja
            R.cap(X(-0.18), Y(wy * 0.55), 0.13 * s, X(-0.42), Y(wy), 0.04 * s, 1, 1)
        }
        /// Cada pájaro entra volando por su lado, frena, se posa con un pequeño rebote y pliega las alas.
        private func arrive(_ px: Double, _ dir: Double, _ tau: Double, _ sing: Bool, _ t: Double) {
            if tau < 0 { return }
            if tau < FLIGHT {
                // web: los dos entran por su borde. Aquí el de la izquierda bajaría a través de la columna de
                // texto (y no se vería): entra en diagonal desde arriba, a la derecha del texto.
                let uu = tau / FLIGHT, e = 1 - pow(1 - uu, 3), from = dir > 0 ? px - S * 1.6 : L.w + S * 1.2
                let drop = dir > 0 ? -S * 1.2 - y : 0
                let fy = y + drop * (1 - e) - S * 0.2 * (1 - e) - sin(uu * Double.pi) * S * 0.12 + sin(t * 9) * 2 * (1 - e)
                flying(from + (px - from) * e, fy, S, dir, sin(t * 16))
            } else {
                let settle = max(0, 1 - (tau - FLIGHT) / 0.3)
                perched(px, y + settle * S * 0.05 - (sing ? S * 0.04 : 0), S, dir, sing)
            }
        }
        private func rnd() -> Double { noteSeed += 1; return hash(noteSeed, 907) }   // web: Math.random
        override func frame(_ t: Double, _ dt: Double) {
            let tau = self.tau(t, dt), talk = tau - TALK
            let turn = talk >= 0 ? Int((talk / 3.2).rounded(.down)) % 2 : -1
            let beat = Int(t * 5) % 2 == 1
            let S = self.S, perch = self.perch, xa = self.xa, xb = self.xb
            R.clear()
            R.cap(xa - S * 1.1, perch + 1, 1.6, xb + S * 1.1, perch + 2.5, 1.6, 0.8, 3)                  // rama
            R.cap(xa - S * 0.6, perch + 1, 1.2, xa - S * 0.9, perch - S * 0.24, 0.9, 0.7, 3)
            R.cap(xb + S * 0.65, perch + 2, 1.2, xb + S * 0.98, perch - S * 0.2, 0.9, 0.7, 3)
            let leaves: [(Double, Double)] = [(xa - S * 0.9, perch - S * 0.24), (xb + S * 0.98, perch - S * 0.2),
                                              (xa - S * 1.1, perch), (xb + S * 1.1, perch + 2)]
            for (lx, ly) in leaves {   // hojitas
                R.cap(lx, ly, S * 0.07, lx + sin(t * 1.3 + lx) * 2, ly - S * 0.16, S * 0.02, 0.6, 3)
            }
            arrive(xa, 1, tau, turn == 0 && beat, t)
            arrive(xb, -1, tau - 0.6, turn == 1 && beat, t)
            // Sobre foto oscura se invierte el papel de la web: cuerpo LINO, pico ARCILLA, rama TRIGO.
            R.each { x, cy, tone, m in
                if tone < 0.16 { return }
                let g = tone > 0.8 && m == 1 ? Duet.BIG : Duet.SMALL
                let rgb = m == 2 ? ARCILLA : m == 3 ? TRIGO : LINO
                L.cell(x, cy, g, rgb, m == 3 ? 0.34 + 0.4 * tone : 0.3 + 0.62 * tone)
            }
            acc += dt
            if turn >= 0 && acc > 0.4 {
                acc = 0
                let es = turn == 0
                let vx = (es ? 1.0 : -1.0) * (2 + 7 * rnd()), ch = (es ? Duet.ES : Duet.EN)[Int(rnd() * 8)]
                notes.append(Note(x: es ? xa + S * 0.76 : xb - S * 0.76, y: y - S * 0.42, vx: vx, ch: ch, es: es,
                                  age: 0, ph: rnd() * TAU))
            }
            var i = notes.count - 1
            while i >= 0 {
                notes[i].age += dt
                if notes[i].age > 3.2 { notes.remove(at: i); i -= 1; continue }
                notes[i].x += notes[i].vx * dt; notes[i].y -= (9 + S * 0.12) * dt
                let n = notes[i]
                // web: español en ARCILLA y inglés en MUSGO (sobre papel); sobre oscuro, PETALO y LIQUEN.
                L.put(n.x + sin(n.age * 2.4 + n.ph) * 4, n.y, n.ch, n.es ? PETALO : LIQUEN, 0.95 * (1 - n.age / 3.2))
                i -= 1
            }
        }
    }

    // MARK: hummer — rama de campanillas y un colibrí que va de flor en flor; con el disparo, se posa
    final class Hummer: Sketch {
        let R: Raster, plant: Bool, cx: Double, s: Double, g: Double, top = 14.0
        var bx: Double, by: Double, target = 0, since = 0.0

        override init(_ L: Layer) {
            R = Raster(L)
            // web: la planta crece entre el texto y la tarjeta de requisitos. Aquí, en el hueco a la derecha del texto.
            let right = L.avoid.map { Double($0.maxX) }.max() ?? 0
            let gap = (L.w - 24) - right
            plant = gap >= 96
            cx = plant ? right + gap * 0.62 : 0       // web: .8 del hueco (junto a la tarjeta, que aquí no existe)
            // La diapositiva deja un hueco ~3 veces más ancho que el de la web y la foto es más cargada:
            // la planta y el colibrí crecen con el hueco (hasta 1,6×) para que se lean con celdas de 9 pt.
            g = plant ? clamp(gap / 280, 1, 1.6) : 1
            s = clamp(gap * 0.4, 28, 50) * g
            bx = L.w * 0.6; by = L.h * 0.4
            super.init(L)
        }
        private func stem(_ uu: Double, _ t: Double) -> (Double, Double) {
            (cx + (sin(t * 0.7) * 5 * uu * uu - sin(uu * 3) * 6) * g, L.h + 2 - (L.h - top) * uu)
        }
        private func hummingbird(_ x: Double, _ y: Double, _ s: Double, _ dir: Double, _ t: Double, perched: Bool) {
            func X(_ v: Double) -> Double { x + dir * v * s }
            func Y(_ v: Double) -> Double { y + v * s }
            if !perched {
                for ph in [0, 1.6] {   // alas: dos posiciones a la vez, para que se vean borrosas
                    let a = sin(t * 34 + ph) * 1.05 - 0.55
                    R.cap(X(0.02), Y(-0.1), 0.13 * s, X(0.02 - cos(a) * 0.6), Y(-0.2 - sin(a) * 0.6), 0.03 * s, 0.42, 3)
                }
            }
            R.cap(X(-0.35), Y(0.28), 0.09 * s, X(-0.62), Y(0.52), 0.03 * s, 0.8, 3)       // cola
            R.cap(X(-0.35), Y(0.28), 0.1 * s, X(0.12), Y(-0.08), 0.17 * s, 0.7, 3)        // cuerpo
            if perched {   // posado: el ala plegada sobre el lomo (no existe en la web)
                let a = -0.65
                R.cap(X(0.02), Y(-0.1), 0.12 * s, X(0.02 - cos(a) * 0.6), Y(-0.2 - sin(a) * 0.6), 0.03 * s, 0.45, 3)
            }
            R.cap(X(0.16), Y(-0.02), 0.09 * s, X(0.24), Y(-0.1), 0.08 * s, 1, 4)          // garganta
            R.cap(X(0.3), Y(-0.24), 0.13 * s, X(0.3), Y(-0.24), 0.13 * s, 0.9, 3)         // cabeza
            R.cap(X(0.4), Y(-0.26), 0.028 * s, X(0.88), Y(-0.3), 0.014 * s, 1, 4)         // pico
            R.cap(X(0.33), Y(-0.27), 0.03 * s, X(0.33), Y(-0.27), 0.03 * s, 0, 0)         // ojo
        }
        override func frame(_ t: Double, _ dt: Double) {
            R.clear()
            var spots: [(Double, Double, Double)] = []
            var rest: (Double, Double, Double)?
            if plant {
                var (px, py) = stem(0, t)
                for i in 1...12 {
                    let (x, y) = stem(Double(i) / 12, t)
                    R.cap(px, py, 1.6 * g, x, y, 1.2 * g, 0.9, 1); px = x; py = y
                }
                for uu in [0.3, 0.52, 0.74] {
                    let (x, y) = stem(uu, t)
                    let ex = x - 15 * g, ey = y + (9 + sin(t * 1.3 + uu * 9) * 1.5) * g
                    R.cap(x, y, 0.9 * g, ex, ey - 6 * g, 0.9 * g, 0.8, 1)                  // pedúnculo
                    R.cap(ex, ey - 6 * g, 2.6 * g, ex, ey + 11 * g, 8 * g, 0.8, 2)         // campanilla
                    R.cap(ex, ey + 15 * g, 1.1 * g, ex, ey + 22 * g, 0.9 * g, 0.9, 2)      // estambre
                    R.cap(x, y, 5 * g, x + 14 * g, y - 6 * g, 0.8 * g, 0.7, 1)             // hoja al otro lado
                    spots.append((ex - s * 0.95 - 8 * g, ey + 14 * g, 1))
                }
                // Ramita donde se posa al dispararse (en la web descansa sobre el titular).
                let (x, y) = stem(0.86, t)
                R.cap(x, y, 1.6 * g, x - s * 1.05, y - s * 0.07, 1.1 * g, 0.9, 1)
                rest = (x - s * 0.62, y - s * 0.4, -1)
            } else {
                spots = [(L.w * 0.82, L.h * 0.3, -1), (L.w * 0.93, L.h * 0.62, -1), (L.w * 0.7, L.h * 0.78, 1)]
            }
            since += dt
            if since > 3.6 {
                since = 0
                target = (target + 1 + Int(hash(t * 10, 5) * 2)) % spots.count
            }
            let resting = rest != nil && (fired || (dt == 0 && forceArrive))
            let (tx, ty, dir) = resting ? rest! : spots[target % spots.count]
            let k = dt != 0 ? min(1, dt * 3.2) : 1
            bx += (tx - bx) * k; by += (ty - by) * k
            let still = resting && hypot(tx - bx, ty - by) < 1.5
            if still { bx = tx; by = ty }
            hummingbird(still ? bx : bx + sin(t * 5) * 1.6, still ? by : by + sin(t * 7.3) * 2.2, s, dir, t, perched: still)
            R.each { x, y, tone, m in
                if tone >= BAYER[(x & 3) + (y & 3) * 4] * 0.8 {
                    L.dot(x, y, m == 2 ? PETALO : m == 3 ? MENTA : m == 4 ? LINO : LIQUEN, m == 1 ? 0.7 : 0.86, 0.66)
                }
            }
        }
    }

    // MARK: gallop — caballos de letras al galope sobre la hierba, con llovizna
    final class Horse {
        let cols: Int, rows: Int, aspect: Double, W: Int, H: Int, S: Double, ox: Double, gy: Double
        let GROUND = 81.0
        private var buf: [UInt8], sh: [Double] = []

        static func size(_ rows: Int, _ aspect: Double) -> Int {
            Int((198 * ((Double(rows) * 2 * aspect - 1.5) / 146) / 2).rounded(.up)) + 2
        }
        init(_ cols: Int, _ rows: Int, _ aspect: Double) {
            self.cols = cols; self.rows = rows; self.aspect = aspect
            W = cols * 2; H = rows * 2
            buf = [UInt8](repeating: 0, count: W * H)
            S = (Double(H) * aspect - 1.5) / 146; ox = 105 * S + 1; gy = Double(H) * aspect - 0.5
        }
        private func cap(_ ax: Double, _ ay: Double, _ ar: Double, _ bx: Double, _ by: Double, _ br: Double, _ m: UInt8) {
            let rm = max(ar, br)
            let x0 = max(0, Int((min(ax, bx) - rm).rounded(.down))), x1 = min(W - 1, Int((max(ax, bx) + rm).rounded(.up)))
            let y0 = max(0, Int(((min(ay, by) - rm) / aspect).rounded(.down)))
            let y1 = min(H - 1, Int(((max(ay, by) + rm) / aspect).rounded(.up)))
            if x1 < x0 || y1 < y0 { return }
            let dx = bx - ax, dy = by - ay, l2v = dx * dx + dy * dy, l2 = l2v == 0 ? 1e-9 : l2v
            let W = self.W, aspect = self.aspect
            buf.withUnsafeMutableBufferPointer { b in
                for j in y0...y1 {
                    let py = (Double(j) + 0.5) * aspect - ay
                    for i in x0...x1 {
                        let px = Double(i) + 0.5 - ax, t = clamp((px * dx + py * dy) / l2)
                        let qx = px - t * dx, qy = py - t * dy, r = ar + (br - ar) * t
                        if qx * qx + qy * qy <= r * r { b[j * W + i] = m }
                    }
                }
            }
        }
        private func pose(_ phi: Double) {
            sh.removeAll(keepingCapacity: true)
            let uu = TAU * phi, pitch = 4 * DEG * cos(uu - 0.3), bob = -3 * cos(uu - TAU * 0.85)
            let cp = cos(pitch), sp = sin(pitch)
            func add(_ ax: Double, _ ay: Double, _ ar: Double, _ bx: Double, _ by: Double, _ br: Double, _ part: Double) {
                sh.append(ax * cp + ay * sp); sh.append(ay * cp - ax * sp + bob); sh.append(ar)
                sh.append(bx * cp + by * sp); sh.append(by * cp - bx * sp + bob); sh.append(br); sh.append(part)
            }
            func front(_ p: Double, _ part: Double, _ xo: Double) {
                let a = TAU * p, c = cos(a), fl = max(0, -sin(a))
                let a1 = (2 + 38 * c) * DEG, a2 = a1 - 95 * DEG * fl, a3 = a2 + (14 - 45 * fl) * DEG
                let k = 1 + 0.6 * (1 / cos(a1) - 1) * (1 - fl), x0 = 34 + xo, y0 = 6.0
                let x1 = x0 + 34 * k * sin(a1), y1 = y0 + 34 * k * cos(a1)
                let x2 = x1 + 24 * k * sin(a2), y2 = y1 + 24 * k * cos(a2)
                add(x0, y0, 9.5, x1, y1, 4.6, part); add(x1, y1, 4.6, x2, y2, 3.8, part)
                add(x2, y2, 3.8, x2 + 9 * sin(a3), y2 + 9 * cos(a3), 4.4, part)
            }
            func hind(_ p: Double, _ part: Double, _ xo: Double) {
                let a = TAU * p, c = cos(a), fl = max(0, -sin(a))
                let h1 = (18 + 26 * c) * DEG, h2 = (-28 + 30 * c - 40 * fl) * DEG, h3 = (34 * c + 45 * fl) * DEG
                let h4 = h3 + (25 - 45 * fl) * DEG
                let k = 1 + 0.5 * (1 / cos((-5 + 30 * c) * DEG) - 1) * (1 - fl), x0 = -34 + xo
                let x1 = x0 + 22 * sin(h1), y1 = 22 * cos(h1)
                let x2 = x1 + 26 * k * sin(h2), y2 = y1 + 26 * k * cos(h2)
                let x3 = x2 + 22 * k * sin(h3), y3 = y2 + 22 * k * cos(h3)
                add(x0, 0, 14, x1, y1, 8.5, part); add(x1, y1, 8, x2, y2, 4.6, part)
                add(x2, y2, 4.2, x3, y3, 3.8, part); add(x3, y3, 3.8, x3 + 8 * sin(h4), y3 + 8 * cos(h4), 4.4, part)
            }
            hind(phi, 1, 4); front(phi - 0.4, 1, 4)
            var tx = -50.0, ty = -9.0
            let tr: [Double] = [5.5, 6, 5, 3.4, 1.2], tb: [Double] = [-18, -4, 12, 26], ta: [Double] = [8, 12, 16, 20]
            for i in 0..<4 {
                let b = (tb[i] + ta[i] * sin(uu - 0.5 - Double(i) * 0.8)) * DEG, nx = tx - 13 * cos(b), ny = ty + 13 * sin(b)
                add(tx, ty, tr[i], nx, ny, tr[i + 1], 2); tx = nx; ty = ny
            }
            add(-32, -1, 19.5, -32, -1, 19.5, 2); add(30, 2, 21, 30, 2, 21, 2); add(-32, -4, 16, 30, -2, 19, 2)
            let tn = (44 + 7 * cos(uu)) * DEG, px = 36 + 46 * cos(tn), py = -10 - 46 * sin(tn)
            add(26, -6, 17, 40, -22, 13, 2); add(36, -10, 16, px, py, 8.5, 2)
            let th = (38 + 4 * sin(uu)) * DEG, hx = px + 1, hy = py + 2
            add(hx, hy, 8.5, hx + 30 * cos(th), hy + 30 * sin(th), 5.2, 2)
            let jx = hx + 8 * cos(th) - 3 * sin(th), jy = hy + 8 * sin(th) + 3 * cos(th)
            add(jx, jy, 8, jx, jy, 8, 2)
            add(px - 2, py - 6, 2.8, px - 7, py - 16, 0.9, 2); add(px + 3, py - 6, 2.8, px, py - 16, 0.9, 2)
            for i in 0..<5 {
                let di = Double(i), t = 0.2 + 0.18 * di, r = 14 - 7.5 * t
                let bx = 36 + (px - 36) * t - sin(tn) * r, by = -10 + (py + 10) * t - cos(tn) * r
                let w = (-12 + 16 * sin(2 * uu - di * 0.9)) * DEG, len = 13 + di
                add(bx, by, 4, bx - len * cos(w), by + len * sin(w), 1.2, 2)
            }
            hind(phi - 0.1, 3, 0); front(phi - 0.5, 3, 0)
        }
        @inline(__always) private func edge(_ b: UnsafeBufferPointer<UInt8>, _ i: Int, _ j: Int) -> Int {
            let m = b[j * W + i]
            if m == 0 { return 0 }
            let e = (i > 0 && b[j * W + i - 1] < m) || (i < W - 1 && b[j * W + i + 1] < m)
                || (j > 0 && b[(j - 1) * W + i] < m) || (j < H - 1 && b[(j + 1) * W + i] < m)
            return e ? Int(m) : 0
        }
        /// each(col, row, parte): parte 0 = interior, 1 = pata lejana, 2 = cuerpo, 3 = pata cercana.
        func draw(_ phi: Double, _ each: (Int, Int, Int) -> Void) {
            for i in buf.indices { buf[i] = 0 }
            pose(phi)
            var k = 0
            while k < sh.count {
                cap(ox + S * sh[k], gy - S * (GROUND - sh[k + 1]), max(S * sh[k + 2], 0.9),
                    ox + S * sh[k + 3], gy - S * (GROUND - sh[k + 4]), max(S * sh[k + 5], 0.9), UInt8(sh[k + 6]))
                k += 7
            }
            let W = self.W
            buf.withUnsafeBufferPointer { b in
                for y in 0..<rows {
                    for x in 0..<cols {
                        let i = x * 2, j = y * 2, o = j * W + i
                        let e = max(edge(b, i, j), edge(b, i + 1, j), edge(b, i, j + 1), edge(b, i + 1, j + 1))
                        if e != 0 { each(x, y, e) } else if b[o] != 0 || b[o + 1] != 0 || b[o + W] != 0 || b[o + W + 1] != 0 {
                            each(x, y, 0)
                        }
                    }
                }
            }
        }
    }

    final class Gallop: Sketch {
        struct Rider { let draw: Horse, cols: Int, rows: Int, c0: Int, r0: Int, speed: Double, ph: Double, dim: Double, delay: Double }
        let grass: Thicket, herd: [Rider], floorRow: Int, edge: Double
        let RUN = 2.8
        static let DUST = u("."), DUST2 = u("'")

        override init(_ L: Layer) {
            // Antes del disparo: hierba (la «pradera» de la web, en tintas para fondo oscuro) y llovizna.
            grass = Thicket(L, tall: 8, stem: (LIQUEN, 0.5), blooms: [(PETALO, 0.9), (MENTA, 0.8), (MIEL, 0.78)])
            // web: sobre el borde de las tarjetas, a la derecha del titular. Aquí: de pie sobre la hierba, a la derecha.
            let floor = L.rows - 1
            let aspect = L.ch / L.cw
            let left = L.w * 0.3 + L.cw * 5, right = L.w - L.cw * 2
            let room = Int(((right - left) / L.cw).rounded(.down)), first = Int((left / L.cw).rounded(.down))
            var rows = min(22, floor - 1)
            while rows >= 9 && Horse.size(rows, aspect) > room - 4 { rows -= 1 }
            var herd: [Rider] = []
            if rows >= 9 {
                let cols = Horse.size(rows, aspect)
                let lead = Rider(draw: Horse(cols, rows, aspect), cols: cols, rows: rows, c0: first + room - cols - 2,
                                 r0: floor - rows, speed: 1.45, ph: 0, dim: 1, delay: 0)
                herd.append(lead)
                // Si queda sitio a su izquierda, un segundo caballo más pequeño lo sigue.
                let rows2 = Int(jsRound(Double(rows) * 0.66)), cols2 = Horse.size(rows2, aspect)
                if rows2 >= 9 && lead.c0 - first >= cols2 + 4 {
                    let c0 = first + Int(jsRound(Double(lead.c0 - first - cols2) * 0.45))
                    herd.insert(Rider(draw: Horse(cols2, rows2, aspect), cols: cols2, rows: rows2, c0: c0, r0: floor - rows2,
                                      speed: 1.58, ph: 0.37, dim: 0.62, delay: 0.5), at: 0)
                }
            }
            self.herd = herd; floorRow = floor
            // Detrás del texto se atenúan (.36), como tras el titular de la web; solo si comparten franja.
            let band0 = Double(floor - rows) * L.ch, band1 = Double(floor) * L.ch
            let behind = L.avoid.filter { Double($0.maxY) > band0 && Double($0.minY) < band1 }
            edge = behind.map { (Double($0.maxX) + 10) / L.cw }.max() ?? -1e9
            super.init(L)
        }
        override func frame(_ t: Double, _ dt: Double) {
            drizzle(L, t, LIQUEN, 0.2, 0.009)
            grass.draw(t)
            let tau = self.tau(t, dt), tick = t * 9
            for h in herd {
                let uu = clamp((tau - h.delay) / RUN)
                if uu <= 0 { continue }
                let c0 = h.c0 - Int(jsRound(Double(h.c0 + h.cols + 6) * pow(1 - uu, 3)))
                let r0 = h.r0, edge = self.edge
                h.draw.draw((t * h.speed + h.ph).truncatingRemainder(dividingBy: 1)) { x, y, part in
                    let col = c0 + x
                    if col < -1 { return }
                    let k = Int((tick * (part != 0 ? 1 : 0.5) + hash(x, y) * 9).rounded(.down))
                    let ink = h.dim * (Double(col) < edge ? 0.36 : 1)
                    if part != 0 {
                        let a = part == 1 ? 0.42 : hash(x + k * 7, y) < 0.3 ? 1 : 0.8
                        L.cell(col, r0 + y, pick(GLYPHS, x, y, k), TRIGO, ink * a)
                    } else if hash(x * 57 + k * 3, y * 91 + k) < 0.5 {
                        L.cell(col, r0 + y, pick(GLYPHS, x + 9, y, k), TRIGO, ink * 0.26)
                    }
                }
                for i in 0..<9 {   // polvo tras los cascos
                    let k = Int((t * 11).rounded(.down)) + i * 17 + h.rows
                    let col = Double(c0) - 3 + hash(k, 3) * Double(h.cols) * 0.5
                    if col > edge {
                        L.cell(col, Double(floorRow) - 0.9 - hash(k, 4) * 2.6, hash(k, 5) < 0.5 ? Gallop.DUST : Gallop.DUST2,
                               TRIGO, h.dim * 0.4)
                    }
                }
            }
        }
    }

    // MARK: lake — ondas sobre el lago, una pata con sus crías, juncos y, con el disparo, una bandada en V
    final class Lake: Sketch {
        static let DUCK = ["   _  ", "__(.)<", "\\___) "].map { u($0) }
        static let BIRD = ["\\ /", "-.-", "/ \\", "-.-"].map { u($0) }
        static let CHICK = u(",('>"), ZERO = u("0")[0], SLASH = u("/")[0], BACK = u("\\")[0], BAR = u("|")[0]
        struct Reed { let c: Int, h: Int, ph: Double, spike: Bool }
        let water: Double, first: Int, sky: Double, reeds: [Reed]

        override init(_ L: Layer) {
            // web: la línea de agua sale de la geometría de la foto del pie (52,7 %). La de la diapositiva
            // (lago-entre-montanas, scaledToFill a lo alto) la tiene al ~52 % del alto.
            water = L.h * 0.52
            first = Int(((water + 4) / L.ch).rounded(.up))
            // web: la bandada cruza entre el contenido y el agua. Aquí el texto ocupa ese alto, así que va por el cielo, encima.
            if let top = L.avoid.map({ Double($0.minY) }).min(), top > 70 {
                sky = clamp(top * 0.5, 36, max(36, water - 60))
            } else { sky = water * 0.35 }
            var reeds: [Reed] = []
            for side in 0..<2 {
                for i in 0..<7 {
                    let id = i + side * 9, c = 2 + i * 2 + Int(hash(id, 81) * 2)
                    reeds.append(Reed(c: side == 1 ? L.cols - 2 - c : c, h: 3 + Int(hash(id, 83) * (L.w < 700 ? 4 : 6)),
                                      ph: hash(id, 84) * TAU, spike: hash(id, 85) < 0.6))
                }
            }
            self.reeds = reeds
            super.init(L)
        }
        override func frame(_ t: Double, _ dt: Double) {
            if first < L.rows {
                for r in first..<L.rows {
                    let s = t * (1 + hash(r, 86) * 1.6) * (r % 2 != 0 ? 1 : -1)
                    let fi0 = s.rounded(.down), f = s - fi0, i0 = Int(fi0)
                    for c in -1...L.cols {
                        let hv = hash(c + i0, r * 7)
                        if hv < 0.07 {
                            L.put((Double(c) - f) * L.cw, Double(r) * L.ch, hv < 0.035 ? tilde : dash, LINO,
                                  0.26 + 0.24 * hash(c + i0, r))
                        }
                    }
                }
            }
            // web: la pata entra desde fuera (tarda ~12 s en asomar). Aquí empieza ya en el agua, a media anchura.
            let x = (t * 11 + 130 + L.w * 0.5).truncatingRemainder(dividingBy: L.w + 260) - 130
            let y = water + (L.h - water) * 0.4 + sin(t * 2.2) * 1.2
            for (i, s) in Lake.DUCK.enumerated() { L.put(x, y + Double(i) * L.ch, s, LINO, 0.64) }
            for k in 1...2 {
                L.put(x - Double(k) * 34 - 6, y + 2 * L.ch + sin(t * 2.6 + Double(k)) * 1.4, Lake.CHICK, LINO, 0.6)
            }
            for k in 0..<7 {
                L.put(x - 96 - Double(k) * 15 - (t * 9).truncatingRemainder(dividingBy: 15), y + 2.1 * L.ch, tilde, LINO,
                      0.36 * (1 - Double(k) / 7))
            }
            for p in reeds {
                var prev = 0
                for k in 0..<p.h {
                    let off = Int(jsRound((sin(t * 1.1 + p.ph + Double(k) * 0.3) * 0.6 + 0.5) * Double(k + 1) / Double(p.h) * 1.4))
                    let top = k == p.h - 1
                    let g = top ? (p.spike ? Lake.ZERO : tick) : off > prev ? Lake.SLASH : off < prev ? Lake.BACK : Lake.BAR
                    L.cell(p.c + off, L.rows - 1 - k, g, LINO, top && p.spike ? 0.62 : 0.44)
                    prev = off
                }
            }
            // web: vuelta continua (t·.04 + .35) mod 1,5. Aquí la V solo cruza tras el disparo, desde el borde derecho.
            let lap: Double
            if dt == 0 {
                guard fired || forceArrive else { return }
                lap = 0.5                                                    // fotograma fijo: a mitad del cruce
            } else if settled {
                lap = (t * 0.04 + 0.35).truncatingRemainder(dividingBy: 1.5)
            } else if start >= 0 {
                lap = ((t - start) * 0.04 + 0.05).truncatingRemainder(dividingBy: 1.5)
            } else { return }
            if lap < 1 {
                for i in 0..<7 {
                    let k = Double((i + 1) >> 1), side = i % 2 != 0 ? 1.0 : -1.0
                    let bx = L.w + 90 - lap * (L.w + 320) + k * 30, by = sky + side * k * 9 + sin(t * 0.7 + Double(i)) * 4
                    L.put(bx, by, Lake.BIRD[Int(t * 5 + Double(i) * 1.7) % 4], LINO, 0.5)
                }
            }
        }
    }
}
