import Foundation
import simd

/// ARKit mesh sınıflandırmasından (duvar/zemin/tavan/pencere/kapı/masa/koltuk) gerçek oda ölçüleri çıkarır.
enum Analyzer {
    /// Oda izdüşümü: alan, boy/en ve hücre ızgarası.
    struct Footprint {
        var area: Float
        var length: Float
        var width: Float
        var inside: [Bool]
        var nx: Int, ny: Int
        var ox: Float, oy: Float
        var cell: Float

        /// p noktasının r metre çevresinde oda içi hücre var mı?
        func near(_ p: SIMD2<Float>, _ r: Float) -> Bool {
            let ix = Int(floor((p.x - ox) / cell)), iy = Int(floor((p.y - oy) / cell))
            let k = Int(ceil(r / cell))
            for dy in -k...k {
                for dx in -k...k {
                    let x = ix + dx, y = iy + dy
                    if x >= 0 && y >= 0 && x < nx && y < ny && inside[y * nx + x] { return true }
                }
            }
            return false
        }
    }

    struct Key: Hashable { var x: Int; var y: Int; var z: Int }

    static func components(_ idx: [Int], _ cent: [SIMD3<Float>], cell: Float) -> [[Int]] {
        func key(_ p: SIMD3<Float>) -> Key {
            Key(x: Int(floor(p.x / cell)), y: Int(floor(p.y / cell)), z: Int(floor(p.z / cell)))
        }
        var map: [Key: [Int]] = [:]
        for i in idx { map[key(cent[i]), default: []].append(i) }
        var seen = Set<Key>()
        var out: [[Int]] = []
        for k in map.keys where !seen.contains(k) {
            var stack = [k]; seen.insert(k)
            var comp: [Int] = []
            while let c = stack.popLast() {
                comp += map[c] ?? []
                for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                    let n = Key(x: c.x + dx, y: c.y + dy, z: c.z + dz)
                    if map[n] != nil && !seen.contains(n) { seen.insert(n); stack.append(n) }
                } } }
            }
            out.append(comp)
        }
        return out
    }

    static func median(_ a: [Float]) -> Float? {
        if a.isEmpty { return nil }
        let s = a.sorted(); return s[s.count / 2]
    }

    struct Item { var p: Float; var t: Float; var y: Float; var a: Float }

    /// p'ye göre (aralık > gap) böl.
    static func split(_ items: [Item], by key: (Item) -> Float, gap: Float) -> [[Item]] {
        let s = items.sorted { key($0) < key($1) }
        var out: [[Item]] = []
        var cur: [Item] = []
        for it in s {
            if let last = cur.last, key(it) - key(last) > gap { out.append(cur); cur = [] }
            cur.append(it)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Yerleşim alanı (m²): zemin, tavan ve mobilya üçgenlerinin yatay izdüşümü.
    /// Küçük boşluklar kapatılır; dışarıdan ulaşılamayan iç boşluklar da alana katılır.
    static func footprintArea(_ m: MergedMesh, uv: (SIMD3<Float>) -> SIMD2<Float>,
                              floorY: Float?, ceilY: Float?) -> Footprint? {
        struct T { var a: SIMD2<Float>; var b: SIMD2<Float>; var c: SIMD2<Float> }
        var core: [T] = []
        var extra: [T] = []
        var fmn = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var fmx = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        for i in 0..<m.triangles.count {
            let cl = i < m.faceClass.count ? m.faceClass[i] : 0
            if cl == 1 || cl == 6 || cl == 7 { continue }      // duvar, pencere, kapı: sınır çizgisidir, alan değil
            let t = m.triangles[i]
            let a = m.vertices[Int(t.x)], b = m.vertices[Int(t.y)], c = m.vertices[Int(t.z)]
            let tri = T(a: uv(a), b: uv(b), c: uv(c))
            if cl == 2 || cl == 3 {
                core.append(tri)
                fmn = simd_min(fmn, simd_min(tri.a, simd_min(tri.b, tri.c)))
                fmx = simd_max(fmx, simd_max(tri.a, simd_max(tri.b, tri.c)))
            } else {
                let cy = (a.y + b.y + c.y) / 3
                if let f = floorY, cy < f - 0.1 { continue }
                if let ce = ceilY, cy > ce + 0.1 { continue }
                extra.append(tri)
            }
        }
        if core.count < 20 { return nil }

        let pad: Float = 0.1
        let lo = fmn - SIMD2<Float>(repeating: pad)
        let hi = fmx + SIMD2<Float>(repeating: pad)
        var all = core
        for t in extra {
            let cc = (t.a + t.b + t.c) / 3
            if cc.x >= lo.x && cc.x <= hi.x && cc.y >= lo.y && cc.y <= hi.y { all.append(t) }
        }

        var cell: Float = 0.05
        let margin = 6
        var nx = Int(ceil((hi.x - lo.x) / cell)) + 2 * margin + 1
        var ny = Int(ceil((hi.y - lo.y) / cell)) + 2 * margin + 1
        if nx * ny > 1_500_000 {
            cell = 0.1
            nx = Int(ceil((hi.x - lo.x) / cell)) + 2 * margin + 1
            ny = Int(ceil((hi.y - lo.y) / cell)) + 2 * margin + 1
        }
        if nx * ny > 1_500_000 || nx <= 0 || ny <= 0 { return nil }
        let ox = lo.x - Float(margin) * cell
        let oy = lo.y - Float(margin) * cell

        var grid = [Bool](repeating: false, count: nx * ny)
        func mark(_ p: SIMD2<Float>) {
            let ix = Int(floor((p.x - ox) / cell)), iy = Int(floor((p.y - oy) / cell))
            if ix >= 0 && iy >= 0 && ix < nx && iy < ny { grid[iy * nx + ix] = true }
        }
        for t in all {
            let mn = simd_min(t.a, simd_min(t.b, t.c))
            let mx = simd_max(t.a, simd_max(t.b, t.c))
            let x0 = max(0, Int(floor((mn.x - ox) / cell)))
            let x1 = min(nx - 1, Int(floor((mx.x - ox) / cell)))
            let y0 = max(0, Int(floor((mn.y - oy) / cell)))
            let y1 = min(ny - 1, Int(floor((mx.y - oy) / cell)))
            let d1: Float = (t.b.y - t.c.y) * (t.a.x - t.c.x)
            let d2: Float = (t.c.x - t.b.x) * (t.a.y - t.c.y)
            let d = d1 + d2
            // İnce / dikey üçgenler hücre merkezine denk gelmeyebilir: köşe ve orta noktalarını işaretle
            if x1 - x0 < 2 || y1 - y0 < 2 || abs(d) < 1e-9 {
                mark(t.a); mark(t.b); mark(t.c)
                mark((t.a + t.b) / 2); mark((t.b + t.c) / 2); mark((t.c + t.a) / 2)
                mark((t.a + t.b + t.c) / 3)
            }
            if x1 < x0 || y1 < y0 || abs(d) < 1e-9 { continue }
            for iy in y0...y1 {
                for ix in x0...x1 {
                    if grid[iy * nx + ix] { continue }
                    let px = ox + (Float(ix) + 0.5) * cell
                    let py = oy + (Float(iy) + 0.5) * cell
                    let n1: Float = (t.b.y - t.c.y) * (px - t.c.x) + (t.c.x - t.b.x) * (py - t.c.y)
                    let n2: Float = (t.c.y - t.a.y) * (px - t.c.x) + (t.a.x - t.c.x) * (py - t.c.y)
                    let w1 = n1 / d, w2 = n2 / d
                    if w1 >= 0 && w2 >= 0 && w1 + w2 <= 1 { grid[iy * nx + ix] = true }
                }
            }
        }

        func morph(_ g: [Bool], _ r: Int, _ grow: Bool) -> [Bool] {
            var h = g
            for y in 0..<ny {
                for x in 0..<nx {
                    var v = !grow
                    for k in -r...r {
                        let xx = x + k
                        let s = (xx >= 0 && xx < nx) ? g[y * nx + xx] : false
                        if grow { if s { v = true; break } } else { if !s { v = false; break } }
                    }
                    h[y * nx + x] = v
                }
            }
            var o = h
            for y in 0..<ny {
                for x in 0..<nx {
                    var v = !grow
                    for k in -r...r {
                        let yy = y + k
                        let s = (yy >= 0 && yy < ny) ? h[yy * nx + x] : false
                        if grow { if s { v = true; break } } else { if !s { v = false; break } }
                    }
                    o[y * nx + x] = v
                }
            }
            return o
        }
        // Kapama: küçük boşlukları doldurur, sınırı kaydırmaz
        let closed = morph(morph(grid, 4, true), 4, false)

        // Dışarıdan ulaşılabilen hücreler dış kabul edilir; kalan her şey oda alanıdır
        var outside = [Bool](repeating: false, count: nx * ny)
        var stack: [Int] = []
        func push(_ k: Int) {
            if !closed[k] && !outside[k] { outside[k] = true; stack.append(k) }
        }
        for x in 0..<nx { push(x); push((ny - 1) * nx + x) }
        for y in 0..<ny { push(y * nx); push(y * nx + nx - 1) }
        while let k = stack.popLast() {
            let x = k % nx, y = k / nx
            if x > 0 { push(k - 1) }
            if x < nx - 1 { push(k + 1) }
            if y > 0 { push(k - nx) }
            if y < ny - 1 { push(k + nx) }
        }
        var inside = [Bool](repeating: false, count: nx * ny)
        var count = 0
        for k in 0..<(nx * ny) where !outside[k] { inside[k] = true; count += 1 }
        let area = Float(count) * cell * cell
        if area < 1.5 { return nil }

        // Boy / en: iç hücrelerin en küçük alanlı dikdörtgeni (kaba tarama + ince arama). Uçlardaki %0,2 gürültü atılır.
        var xs: [Float] = [], ys: [Float] = []
        let every = max(1, count / 20000)
        var n = 0
        for k in 0..<(nx * ny) where inside[k] {
            if n % every == 0 {
                xs.append(ox + (Float(k % nx) + 0.5) * cell)
                ys.append(oy + (Float(k / nx) + 0.5) * cell)
            }
            n += 1
        }
        func rect(_ deg: Float) -> (Float, Float, Float) {
            let phi = deg * Float.pi / 180
            let cp = cos(phi), sp = sin(phi)
            var us: [Float] = [], vs: [Float] = []
            us.reserveCapacity(xs.count); vs.reserveCapacity(xs.count)
            for i in 0..<xs.count {
                us.append(xs[i] * cp + ys[i] * sp)
                vs.append(-xs[i] * sp + ys[i] * cp)
            }
            us.sort(); vs.sort()
            let lo = Int(Float(us.count - 1) * 0.002), hi = Int(Float(us.count - 1) * 0.998)
            let du = us[hi] - us[lo] + cell, dv = vs[hi] - vs[lo] + cell
            return (du * dv, max(du, dv), min(du, dv))
        }
        var best = rect(0)
        var bestDeg: Float = 0
        var deg: Float = 3
        while deg < 90 {
            let r = rect(deg)
            if r.0 < best.0 { best = r; bestDeg = deg }
            deg += 3
        }
        var fine = bestDeg - 2.5
        while fine <= bestDeg + 2.5 {
            let r = rect(fine)
            if r.0 < best.0 { best = r }
            fine += 0.5
        }
        return Footprint(area: area, length: best.1, width: best.2, inside: inside, nx: nx, ny: ny, ox: ox, oy: oy, cell: cell)
    }

    static func analyze(_ m: MergedMesh) -> Analysis {
        var res = Analysis()
        let nf = m.triangles.count
        guard nf > 0 else { return res }
        var cent = [SIMD3<Float>](repeating: .zero, count: nf)
        var nrm = [SIMD3<Float>](repeating: SIMD3<Float>(0, 1, 0), count: nf)
        var ar = [Float](repeating: 0, count: nf)
        var byClass = [[Int]](repeating: [], count: 8)
        for i in 0..<nf {
            let t = m.triangles[i]
            let a = m.vertices[Int(t.x)], b = m.vertices[Int(t.y)], c = m.vertices[Int(t.z)]
            let cr = simd_cross(b - a, c - a)
            let l = simd_length(cr)
            ar[i] = 0.5 * l
            if l > 1e-9 { nrm[i] = cr / l }
            cent[i] = (a + b + c) / 3
            let cl = Int(i < m.faceClass.count ? m.faceClass[i] : 0)
            if cl < 8 { byClass[cl].append(i) }
        }

        // Baskın duvar yönü (90° katları)
        var sx: Float = 0, sy: Float = 0
        for i in byClass[1] {
            let th = atan2(nrm[i].z, nrm[i].x)
            sx += ar[i] * cos(4 * th); sy += ar[i] * sin(4 * th)
        }
        let phi: Float = (sx == 0 && sy == 0) ? 0 : atan2(sy, sx) / 4
        let cp = cos(phi), sp = sin(phi)
        func uv(_ p: SIMD3<Float>) -> SIMD2<Float> { SIMD2<Float>(p.x * cp + p.z * sp, -p.x * sp + p.z * cp) }
        func axisOf(_ n: SIMD3<Float>) -> Int {
            let q = SIMD2<Float>(n.x * cp + n.z * sp, -n.x * sp + n.z * cp)
            return abs(q.x) >= abs(q.y) ? 0 : 1
        }

        let floorY = median(byClass[2].map { cent[$0].y })
        let ceilY = median(byClass[3].map { cent[$0].y })

        // Duvarlar ve açıklıklar (aynı yöntem)
        func planar(_ faces: [Int], minArea: Float, minLen: Float, pGap: Float, tGap: Float) -> [(Seg, Float)] {
            var out: [(Seg, Float)] = []
            for axis in 0..<2 {
                var items: [Item] = []
                for i in faces where axisOf(nrm[i]) == axis {
                    let q = uv(cent[i])
                    items.append(axis == 0 ? Item(p: q.x, t: q.y, y: cent[i].y, a: ar[i])
                                           : Item(p: q.y, t: q.x, y: cent[i].y, a: ar[i]))
                }
                for g in split(items, by: { $0.p }, gap: pGap) {
                    for w in split(g, by: { $0.t }, gap: tGap) {
                        let A = w.reduce(0) { $0 + $1.a }
                        if A < minArea { continue }
                        let p = w.reduce(0) { $0 + $1.p * $1.a } / A
                        guard let t0 = w.map({ $0.t }).min(), let t1 = w.map({ $0.t }).max(),
                              let y0 = w.map({ $0.y }).min(), let y1 = w.map({ $0.y }).max() else { continue }
                        if t1 - t0 < minLen { continue }
                        let s = axis == 0
                            ? Seg(x1: p, y1: t0, x2: p, y2: t1, h0: y0, h1: y1)
                            : Seg(x1: t0, y1: p, x2: t1, y2: p, h0: y0, h1: y1)
                        out.append((s, A))
                    }
                }
            }
            return out.sorted { $0.1 > $1.1 }
        }

        var walls = planar(byClass[1], minArea: 1.2, minLen: 0.5, pGap: 0.2, tGap: 1.2).prefix(20).map { $0.0 }
        for i in 0..<walls.count {
            if let f = floorY { walls[i].h0 = f }
            if let c = ceilY { walls[i].h1 = c }
        }

        func openings(_ cls: Int) -> [Seg] {
            var out: [(Seg, Float)] = []
            for comp in components(byClass[cls], cent, cell: 0.25) {
                let A = comp.reduce(0) { $0 + ar[$1] }
                if comp.count < 8 || A < 0.25 { continue }
                var n = SIMD3<Float>(0, 0, 0)
                for i in comp { n += nrm[i] * ar[i] }
                let ax = axisOf(n)
                var ps: [Float] = [], ts: [Float] = [], ys: [Float] = []
                for i in comp {
                    let q = uv(cent[i])
                    ps.append(ax == 0 ? q.x : q.y); ts.append(ax == 0 ? q.y : q.x); ys.append(cent[i].y)
                }
                guard let t0 = ts.min(), let t1 = ts.max(), let y0 = ys.min(), let y1 = ys.max() else { continue }
                let p = ps.reduce(0, +) / Float(ps.count)
                let s = ax == 0 ? Seg(x1: p, y1: t0, x2: p, y2: t1, h0: y0, h1: y1)
                                : Seg(x1: t0, y1: p, x2: t1, y2: p, h0: y0, h1: y1)
                if s.length < 0.3 { continue }
                out.append((s, A))
            }
            return out.sorted { $0.1 > $1.1 }.prefix(12).map { $0.0 }
        }
        var wins = openings(6)
        var doors = openings(7)

        // Oda izdüşümü: alan + boy/en; odanın dışına taşan sahte duvar/pencere/kapıları ele
        let fp = footprintArea(m, uv: uv, floorY: floorY, ceilY: ceilY)
        if let f = fp {
            func mid(_ s: Seg) -> SIMD2<Float> { SIMD2<Float>((s.x1 + s.x2) / 2, (s.y1 + s.y2) / 2) }
            let w2 = walls.filter { f.near(mid($0), 0.4) }
            if w2.count >= 2 { walls = w2 }
            wins = wins.filter { f.near(mid($0), 0.5) }
            doors = doors.filter { f.near(mid($0), 0.5) }
        }

        // Nesneler
        var objs: [Obj] = []
        for (cls, name) in [(4, "Masa"), (5, "Koltuk")] {
            for comp in components(byClass[cls], cent, cell: 0.3) {
                let A = comp.reduce(0) { $0 + ar[$1] }
                if comp.count < 30 || A < 0.2 { continue }
                var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
                var mx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
                for i in comp {
                    let t = m.triangles[i]
                    for vi in [Int(t.x), Int(t.y), Int(t.z)] {
                        let v = m.vertices[vi]; let q = uv(v)
                        mn = simd_min(mn, SIMD3<Float>(q.x, v.y, q.y)); mx = simd_max(mx, SIMD3<Float>(q.x, v.y, q.y))
                    }
                }
                objs.append(Obj(kind: name, cx: (mn.x + mx.x) / 2, cy: (mn.z + mx.z) / 2,
                                w: mx.x - mn.x, d: mx.z - mn.z, h: mx.y - mn.y))
            }
        }
        objs = Array(objs.sorted { $0.w * $0.d > $1.w * $1.d }.prefix(20))

        // Sınırlar
        var minU = Float.greatestFiniteMagnitude, maxU = -Float.greatestFiniteMagnitude
        var minV = Float.greatestFiniteMagnitude, maxV = -Float.greatestFiniteMagnitude
        if walls.count >= 2 {
            for s in walls {
                minU = min(minU, s.x1, s.x2); maxU = max(maxU, s.x1, s.x2)
                minV = min(minV, s.y1, s.y2); maxV = max(maxV, s.y1, s.y2)
            }
        } else {
            for v in m.vertices { let q = uv(v); minU = min(minU, q.x); maxU = max(maxU, q.x); minV = min(minV, q.y); maxV = max(maxV, q.y) }
        }
        let du = max(0, maxU - minU), dv = max(0, maxV - minV)
        res.length = max(du, dv); res.width = min(du, dv)

        // Yükseklik
        if let f = floorY, let c = ceilY, c > f { res.height = c - f }
        else if let a = walls.map({ $0.h0 }).min(), let b = walls.map({ $0.h1 }).max() { res.height = b - a }

        // Alan: zemin / tavan / mobilya izdüşümü (duvar tespitinden bağımsız)
        var area = du * dv
        var warns: [String] = []
        if let f = fp {
            area = f.area
            res.length = f.length          // boy/en da oda izdüşümünden (sahte duvarlardan etkilenmez)
            res.width = f.width
        } else {
            warns.append("Zemin/tavan yeterince taranmadı: alan ve boy/en kaba tahmindir. Zemini ve tavanı da tarayın.")
        }
        if floorY == nil { warns.append("Zemin algılanamadı: yükseklik ve alan zayıf. Zemini de tarayın.") }
        if ceilY == nil { warns.append("Tavan algılanamadı: yükseklik duvarlardan tahmin edildi. Tavanı da tarayın.") }
        if walls.count < 3 { warns.append("Yeterli duvar algılanamadı: ölçüler hatalı olabilir. Duvarları baştan sona tarayın.") }
        res.warnings = warns.isEmpty ? nil : warns
        res.area = area
        res.walls = walls
        res.windows = wins
        res.doors = doors
        res.objects = objs
        res.perimeter = walls.reduce(0) { $0 + $1.length }
        return res
    }
}
