import UIKit
import simd

struct KeyFrame {
    var jpeg: Data
    var view: simd_float4x4
    var pos: SIMD3<Float>
    var fwd: SIMD3<Float>
    var fx: Float, fy: Float, cx: Float, cy: Float
    var w: Float, h: Float
    var depth: [Float]
    var dw: Int, dh: Int
}

/// Her üçgen için seçilen kare ve doku koordinatı (diske yazılan sade biçim).
struct TexSource {
    var triKF: [Int16]
    var triUV: [SIMD2<Float>]
    var images: [Data]
}

extension TexSource {
    func encoded() -> Data {
        var d = Data()
        var nt = UInt32(triKF.count)
        d.append(Data(bytes: &nt, count: 4))
        triKF.withUnsafeBytes { d.append(contentsOf: $0) }
        var q = [UInt16](); q.reserveCapacity(triUV.count * 2)
        for u in triUV {
            q.append(UInt16(max(0, min(1, u.x)) * 65535))
            q.append(UInt16(max(0, min(1, u.y)) * 65535))
        }
        q.withUnsafeBytes { d.append(contentsOf: $0) }
        if let z = try? (d as NSData).compressed(using: .lzfse) { return z as Data }
        return d
    }

    static func decode(_ data: Data, images: [Data]) -> TexSource? {
        var raw = data
        if let u = try? (data as NSData).decompressed(using: .lzfse) { raw = u as Data }
        guard raw.count >= 4 else { return nil }
        let total = raw.count
        return raw.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> TexSource? in
            let nt = Int(p.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            guard total >= 4 + nt * 2 + nt * 12 else { return nil }
            var kf = [Int16](); kf.reserveCapacity(nt)
            for i in 0..<nt { kf.append(p.loadUnaligned(fromByteOffset: 4 + i * 2, as: Int16.self)) }
            let base = 4 + nt * 2
            var uv = [SIMD2<Float>](); uv.reserveCapacity(nt * 3)
            for i in 0..<(nt * 3) {
                let a = p.loadUnaligned(fromByteOffset: base + i * 4, as: UInt16.self)
                let b = p.loadUnaligned(fromByteOffset: base + i * 4 + 2, as: UInt16.self)
                uv.append(SIMD2<Float>(Float(a) / 65535, Float(b) / 65535))
            }
            return TexSource(triKF: kf, triUV: uv, images: images)
        }
    }
}

enum Texturer {
    /// Nesne taramasında (yakın mesafe) görünürlük toleransı küçültülür.
    static var depthTolScale: Float = 1

    @inline(__always)
    static func proj(_ kf: KeyFrame, _ p: SIMD3<Float>) -> (Float, Float, Float)? {
        let q = kf.view * SIMD4<Float>(p.x, p.y, p.z, 1)
        let z = q.z
        if z > -0.05 { return nil }
        let px = kf.fx * q.x / (-z) + kf.cx
        let py = kf.fy * q.y / z + kf.cy
        if px < 6 || py < 6 || px > kf.w - 6 || py > kf.h - 6 { return nil }
        return (px, py, -z)
    }

    @inline(__always)
    static func visible(_ kf: KeyFrame, _ px: Float, _ py: Float, _ z: Float, tol: Float) -> Bool {
        if kf.depth.isEmpty { return true }
        let dx = min(kf.dw - 1, max(0, Int(px / kf.w * Float(kf.dw))))
        let dy = min(kf.dh - 1, max(0, Int(py / kf.h * Float(kf.dh))))
        let d = kf.depth[dy * kf.dw + dx]
        if d <= 0 { return true }
        return abs(d - z) < (0.05 + 0.03 * z) * tol * depthTolScale
    }

    static func decodeRGBA(_ data: Data, maxW: Int = 0) -> (bytes: [UInt8], w: Int, h: Int)? {
        guard let img = UIImage(data: data)?.cgImage else { return nil }
        var w = img.width, h = img.height
        if maxW > 0 && w > maxW { h = max(1, h * maxW / w); w = maxW }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = buf.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if ok { return (bytes: buf, w: w, h: h) }
        return nil
    }

    typealias Eval = (score: Float, a: SIMD2<Float>, b: SIMD2<Float>, c: SIMD2<Float>)

    /// Bir üçgenin bir kareden görülüp görülmediğini ve kalitesini değerlendirir.
    static func eval(_ kf: KeyFrame, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ d: SIMD3<Float>,
                     _ c: SIMD3<Float>, _ n: SIMD3<Float>, strict: Bool) -> Eval? {
        let tc = kf.pos - c
        let dist = simd_length(tc)
        if dist < 0.15 || dist > (strict ? 5 : 8) { return nil }
        let cosA = simd_dot(n, tc / dist)            // işaretli: yalnızca kameraya bakan yüzler
        if cosA < (strict ? 0.5 : 0.28) { return nil }
        let tol: Float = strict ? 1 : 2
        guard let pc = proj(kf, c), visible(kf, pc.0, pc.1, pc.2, tol: tol),
              let pa = proj(kf, a), let pb = proj(kf, b), let pd = proj(kf, d) else { return nil }
        if strict {
            var ok = 0
            if visible(kf, pa.0, pa.1, pa.2, tol: 1.5) { ok += 1 }
            if visible(kf, pb.0, pb.1, pb.2, tol: 1.5) { ok += 1 }
            if visible(kf, pd.0, pd.1, pd.2, tol: 1.5) { ok += 1 }
            if ok < 2 { return nil }
        }
        var score = cosA * cosA / (1 + 0.35 * dist)   // karşıdan çekilmiş kareyi güçlü tercih et
        let m = min(min(pc.0, pc.1), min(kf.w - pc.0, kf.h - pc.1)) / kf.w
        if m < 0.08 { score *= 0.6 }
        return (score,
                SIMD2<Float>(pa.0 / kf.w, 1 - pa.1 / kf.h),
                SIMD2<Float>(pb.0 / kf.w, 1 - pb.1 / kf.h),
                SIMD2<Float>(pd.0 / kf.w, 1 - pd.1 / kf.h))
    }

    // MARK: - Ağ hazırlığı

    /// Uzun kenarlı (büyük) üçgenleri böler: doku eşlemesi doğru olur, perspektif eğrilmesi (bantlar) kaybolur.
    static func subdivide(_ m: inout MergedMesh, maxEdge: Float) {
        var verts = m.vertices
        var cols = m.colors
        var cur = m.triangles
        var cls = m.faceClass
        if cls.count != cur.count { cls = [UInt8](repeating: 0, count: cur.count) }
        if cols.count != verts.count { cols = [SIMD3<UInt8>](repeating: SIMD3<UInt8>(150, 150, 150), count: verts.count) }
        for _ in 0..<3 {
            var mid: [UInt64: UInt32] = [:]
            var next: [SIMD3<UInt32>] = []
            var nextCls: [UInt8] = []
            next.reserveCapacity(cur.count)
            nextCls.reserveCapacity(cur.count)
            var changed = false
            func midpoint(_ a: UInt32, _ b: UInt32) -> UInt32 {
                let lo = min(a, b), hi = max(a, b)
                let key = (UInt64(lo) << 32) | UInt64(hi)
                if let v = mid[key] { return v }
                verts.append((verts[Int(a)] + verts[Int(b)]) / 2)
                cols.append(cols[Int(a)])
                let idx = UInt32(verts.count - 1)
                mid[key] = idx
                return idx
            }
            for i in 0..<cur.count {
                let t = cur[i]
                let a = verts[Int(t.x)], b = verts[Int(t.y)], c = verts[Int(t.z)]
                let e = max(simd_distance(a, b), max(simd_distance(b, c), simd_distance(c, a)))
                if e > maxEdge && next.count < 450_000 {
                    let ab = midpoint(t.x, t.y), bc = midpoint(t.y, t.z), ca = midpoint(t.z, t.x)
                    next.append(SIMD3<UInt32>(t.x, ab, ca))
                    next.append(SIMD3<UInt32>(ab, t.y, bc))
                    next.append(SIMD3<UInt32>(ca, bc, t.z))
                    next.append(SIMD3<UInt32>(ab, bc, ca))
                    for _ in 0..<4 { nextCls.append(cls[i]) }
                    changed = true
                } else {
                    next.append(t)
                    nextCls.append(cls[i])
                }
            }
            cur = next
            cls = nextCls
            if !changed { break }
        }
        m.vertices = verts
        m.colors = cols
        m.triangles = cur
        m.faceClass = cls
    }

    /// Yalnızca izdüşüm: görünürlük sınaması yapmadan üçgenin kareye oturup oturmadığına bakar (boşluk doldurma için).
    static func projOnly(_ kf: KeyFrame, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ d: SIMD3<Float>,
                         _ c: SIMD3<Float>, _ n: SIMD3<Float>) -> Eval? {
        let tc = kf.pos - c
        let dist = simd_length(tc)
        if dist < 0.15 || dist > 8 { return nil }
        if simd_dot(n, tc / dist) < 0.05 { return nil }
        guard let pc = proj(kf, c), let pa = proj(kf, a), let pb = proj(kf, b), let pd = proj(kf, d),
              visible(kf, pc.0, pc.1, pc.2, tol: 2.5) else { return nil }   // önündeki eşya arkaya yapışmasın
        return (0.01,
                SIMD2<Float>(pa.0 / kf.w, 1 - pa.1 / kf.h),
                SIMD2<Float>(pb.0 / kf.w, 1 - pb.1 / kf.h),
                SIMD2<Float>(pd.0 / kf.w, 1 - pd.1 / kf.h))
    }

    // MARK: - Pozlama / renk dengeleme (dikiş bantlarını giderir)

    static func sampleLog(_ d: (bytes: [UInt8], w: Int, h: Int), _ uv: SIMD2<Float>) -> SIMD3<Float>? {
        let x = min(d.w - 1, max(0, Int(uv.x * Float(d.w))))
        let y = min(d.h - 1, max(0, Int((1 - uv.y) * Float(d.h))))
        var s = SIMD3<Float>(0, 0, 0)
        var n: Float = 0
        for dy in -1...1 {
            for dx in -1...1 {
                let xx = min(d.w - 1, max(0, x + dx)), yy = min(d.h - 1, max(0, y + dy))
                let o = (yy * d.w + xx) * 4
                s += SIMD3<Float>(Float(d.bytes[o]), Float(d.bytes[o + 1]), Float(d.bytes[o + 2]))
                n += 1
            }
        }
        s = s / n
        if s.min() < 12 || s.max() > 245 { return nil }      // çok karanlık / patlamış pikselleri ölçme
        return SIMD3<Float>(log(s.x), log(s.y), log(s.z))
    }

    /// Her kare için kanal başına log-kazanç: aynı noktayı gösteren komşu kareler aynı parlaklık/renkte görünsün.
    static func levelGains(count K: Int, tris: [SIMD3<UInt32>], nVerts: Int, triKF: [Int16], triUV: [SIMD2<Float>],
                           start: [Int], adj: [Int32], kfs: [KeyFrame]) -> [SIMD3<Float>] {
        var used = [Bool](repeating: false, count: K)
        for k in triKF where k >= 0 { used[Int(k)] = true }
        var small = [(bytes: [UInt8], w: Int, h: Int)?](repeating: nil, count: K)
        for k in 0..<K where used[k] { small[k] = decodeRGBA(kfs[k].jpeg, maxW: 256) }

        var pairSum: [Int: SIMD3<Float>] = [:]
        var pairW: [Int: Float] = [:]
        for v in 0..<nVerts {
            var seen: [(Int, SIMD3<Float>)] = []
            for q in start[v]..<start[v + 1] {
                let j = Int(adj[q])
                let k = Int(triKF[j])
                if k < 0 { continue }
                if seen.contains(where: { $0.0 == k }) { continue }
                let t = tris[j]
                let slot = t.x == UInt32(v) ? 0 : (t.y == UInt32(v) ? 1 : 2)
                if let img = small[k], let c = sampleLog(img, triUV[j * 3 + slot]) { seen.append((k, c)) }
            }
            if seen.count < 2 { continue }
            for a in 0..<seen.count {
                for b in (a + 1)..<seen.count {
                    let (k1, c1) = seen[a]
                    let (k2, c2) = seen[b]
                    let lo = min(k1, k2), hi = max(k1, k2)
                    let d: SIMD3<Float> = k1 < k2 ? (c2 - c1) : (c1 - c2)     // log(parlaklık_hi) - log(parlaklık_lo)
                    pairSum[lo * K + hi, default: SIMD3<Float>(0, 0, 0)] += d
                    pairW[lo * K + hi, default: 0] += 1
                }
            }
        }

        var nb = [[(Int, SIMD3<Float>, Float)]](repeating: [], count: K)
        for (key, sum) in pairSum {
            let w = pairW[key] ?? 1
            if w < 3 { continue }
            let lo = key / K, hi = key % K
            let m = sum / w
            nb[lo].append((hi, m, w))       // g_lo = g_hi + m
            nb[hi].append((lo, SIMD3<Float>(0, 0, 0) - m, w))
        }
        var g = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: K)
        for _ in 0..<400 {
            for k in 0..<K where !nb[k].isEmpty {
                var s = SIMD3<Float>(0, 0, 0)
                var ws: Float = 0
                for (j, m, w) in nb[k] { s += (g[j] + m) * w; ws += w }
                g[k] = s / ws
            }
        }
        // Ortalamayı sıfırla (genel parlaklık korunur) ve uç değerleri sınırla
        var mean = SIMD3<Float>(0, 0, 0)
        var cnt: Float = 0
        for k in 0..<K where !nb[k].isEmpty { mean += g[k]; cnt += 1 }
        if cnt > 0 { mean = mean / cnt }
        for k in 0..<K {
            if nb[k].isEmpty { g[k] = SIMD3<Float>(0, 0, 0); continue }
            let v = g[k] - mean
            g[k] = SIMD3<Float>(min(0.45, max(-0.45, v.x)), min(0.45, max(-0.45, v.y)), min(0.45, max(-0.45, v.z)))
        }
        return g
    }

    static func applyGain(_ jpeg: Data, _ g: SIMD3<Float>) -> Data {
        guard let dec = decodeRGBA(jpeg) else { return jpeg }
        var b = dec.bytes
        let fx = exp(g.x), fy = exp(g.y), fz = exp(g.z)
        var p = 0
        while p < b.count {
            b[p] = UInt8(min(255, Float(b[p]) * fx))
            b[p + 1] = UInt8(min(255, Float(b[p + 1]) * fy))
            b[p + 2] = UInt8(min(255, Float(b[p + 2]) * fz))
            p += 4
        }
        let w = dec.w, h = dec.h
        let out: Data? = b.withUnsafeMutableBytes { ptr -> Data? in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let cg = ctx.makeImage() else { return nil }
            return UIImage(cgImage: cg).jpegData(compressionQuality: 0.82)
        }
        return out ?? jpeg
    }

    /// Her üçgene en uygun kareyi seçer, komşularla tutarlı hale getirir, pozlamayı dengeler, köşe renklerini üretir.
    static func build(_ mesh: inout MergedMesh, _ kfs: [KeyFrame]) -> TexSource? {
        guard !kfs.isEmpty else { return nil }
        subdivide(&mesh, maxEdge: 0.30)
        let nf = mesh.triangles.count
        let verts = mesh.vertices
        let tris = mesh.triangles
        var triKF = [Int16](repeating: -1, count: nf)
        var triScore = [Float](repeating: 0, count: nf)
        var triUV = [SIMD2<Float>](repeating: SIMD2<Float>(0, 0), count: nf * 3)

        func geom(_ i: Int) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)? {
            let t = tris[i]
            let a = verts[Int(t.x)], b = verts[Int(t.y)], d = verts[Int(t.z)]
            let cr = simd_cross(b - a, d - a)
            let l = simd_length(cr)
            if l < 1e-10 { return nil }
            return (a, b, d, (a + b + d) / 3, cr / l)
        }

        // 1) katı seçim, 2) boş kalanlar için gevşek seçim (çok çekirdekli)
        let chunk = 1024
        let nChunks = (nf + chunk - 1) / chunk
        for pass in 0..<2 {
            let strict = pass == 0
            triKF.withUnsafeMutableBufferPointer { kfP in
                triScore.withUnsafeMutableBufferPointer { scP in
                    triUV.withUnsafeMutableBufferPointer { uvP in
                        DispatchQueue.concurrentPerform(iterations: nChunks) { ci in
                            let lo = ci * chunk
                            let hi = min(nf, lo + chunk)
                            for i in lo..<hi where kfP[i] < 0 {
                                guard let g = geom(i) else { continue }
                                var best: Float = 0
                                for k in 0..<kfs.count {
                                    if let e = eval(kfs[k], g.0, g.1, g.2, g.3, g.4, strict: strict), e.score > best {
                                        best = e.score
                                        kfP[i] = Int16(k)
                                        scP[i] = e.score
                                        uvP[i * 3] = e.a
                                        uvP[i * 3 + 1] = e.b
                                        uvP[i * 3 + 2] = e.c
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // 3) komşuluk listesi
        var start = [Int](repeating: 0, count: verts.count + 1)
        for t in tris { start[Int(t.x) + 1] += 1; start[Int(t.y) + 1] += 1; start[Int(t.z) + 1] += 1 }
        for i in 0..<verts.count { start[i + 1] += start[i] }
        var fillPos = start
        var adj = [Int32](repeating: 0, count: nf * 3)
        for i in 0..<nf {
            let t = tris[i]
            for v in [Int(t.x), Int(t.y), Int(t.z)] { adj[fillPos[v]] = Int32(i); fillPos[v] += 1 }
        }

        // 4) komşu tutarlılığı: büyük, bütün parçalar halinde doku (dikiş ve benekleri azaltır)
        for _ in 0..<4 {
            var nKF = triKF, nScore = triScore, nUV = triUV
            for i in 0..<nf {
                guard let g = geom(i) else { continue }
                let t = tris[i]
                var cands: [Int16] = []
                for v in [Int(t.x), Int(t.y), Int(t.z)] {
                    for q in start[v]..<start[v + 1] {
                        let j = Int(adj[q])
                        if j != i && triKF[j] >= 0 { cands.append(triKF[j]) }
                    }
                }
                if cands.isEmpty { continue }
                cands.sort()
                var mode: Int16 = cands[0]; var modeCount = 0
                var run = 0; var prev: Int16 = -2
                for c in cands {
                    if c == prev { run += 1 } else { run = 1; prev = c }
                    if run > modeCount { modeCount = run; mode = c }
                }
                if mode == triKF[i] { continue }
                if let e = eval(kfs[Int(mode)], g.0, g.1, g.2, g.3, g.4, strict: false),
                   triKF[i] < 0 || e.score >= 0.45 * triScore[i] {
                    nKF[i] = mode; nScore[i] = e.score
                    nUV[i * 3] = e.a; nUV[i * 3 + 1] = e.b; nUV[i * 3 + 2] = e.c
                }
            }
            triKF = nKF; triScore = nScore; triUV = nUV
        }

        // 5) boşluk doldurma: hâlâ dokusuz kalanlara komşunun karesini (görünürlük sınaması olmadan) ver
        for _ in 0..<3 {
            var nKF = triKF, nScore = triScore, nUV = triUV
            for i in 0..<nf where triKF[i] < 0 {
                guard let g = geom(i) else { continue }
                let t = tris[i]
                var counts: [Int16: Int] = [:]
                for v in [Int(t.x), Int(t.y), Int(t.z)] {
                    for q in start[v]..<start[v + 1] {
                        let j = Int(adj[q])
                        if j != i && triKF[j] >= 0 { counts[triKF[j], default: 0] += 1 }
                    }
                }
                if counts.isEmpty { continue }
                let order = counts.sorted { $0.value > $1.value }.map { $0.key }
                for k in order.prefix(3) {
                    if let e = projOnly(kfs[Int(k)], g.0, g.1, g.2, g.3, g.4) {
                        nKF[i] = k; nScore[i] = e.score
                        nUV[i * 3] = e.a; nUV[i * 3 + 1] = e.b; nUV[i * 3 + 2] = e.c
                        break
                    }
                }
            }
            triKF = nKF; triScore = nScore; triUV = nUV
        }

        // 6) pozlama / renk dengeleme
        let gains = levelGains(count: kfs.count, tris: tris, nVerts: verts.count, triKF: triKF, triUV: triUV,
                               start: start, adj: adj, kfs: kfs)
        var used = [Bool](repeating: false, count: kfs.count)
        for k in triKF where k >= 0 { used[Int(k)] = true }
        var factor = [SIMD3<Float>](repeating: SIMD3<Float>(1, 1, 1), count: kfs.count)
        var todo: [Int] = []
        for k in 0..<kfs.count where used[k] {
            let g = gains[k]
            factor[k] = SIMD3<Float>(exp(g.x), exp(g.y), exp(g.z))
            if max(abs(g.x), max(abs(g.y), abs(g.z))) > 0.03 { todo.append(k) }
        }
        var leveled = kfs.map { $0.jpeg }
        if !todo.isEmpty {
            leveled.withUnsafeMutableBufferPointer { lp in
                DispatchQueue.concurrentPerform(iterations: todo.count) { n in
                    let k = todo[n]
                    lp[k] = applyGain(kfs[k].jpeg, gains[k])
                }
            }
        }

        // Köşe renklerini seçilen karelerden örnekle (PLY/OBJ için)
        var buckets = [[Int]](repeating: [], count: kfs.count)
        for i in 0..<nf where triKF[i] >= 0 { buckets[Int(triKF[i])].append(i) }
        var sum = [SIMD3<Int>](repeating: SIMD3<Int>(0, 0, 0), count: verts.count)
        var cnt = [Int](repeating: 0, count: verts.count)
        for k in 0..<kfs.count where !buckets[k].isEmpty {
            guard let dec = decodeRGBA(kfs[k].jpeg) else { continue }
            let f = factor[k]
            for i in buckets[k] {
                let t = tris[i]
                let vi = [Int(t.x), Int(t.y), Int(t.z)]
                for j in 0..<3 {
                    let uv = triUV[i * 3 + j]
                    let x = min(dec.w - 1, max(0, Int(uv.x * Float(dec.w))))
                    let y = min(dec.h - 1, max(0, Int((1 - uv.y) * Float(dec.h))))
                    let o = (y * dec.w + x) * 4
                    let r = Int(min(255, Float(dec.bytes[o]) * f.x))
                    let gg = Int(min(255, Float(dec.bytes[o + 1]) * f.y))
                    let bb = Int(min(255, Float(dec.bytes[o + 2]) * f.z))
                    sum[vi[j]] &+= SIMD3<Int>(r, gg, bb)
                    cnt[vi[j]] += 1
                }
            }
        }
        var tot = SIMD3<Int>(0, 0, 0); var tc = 0
        for i in 0..<verts.count where cnt[i] > 0 { tot &+= sum[i] / cnt[i]; tc += 1 }
        let avg = tc > 0 ? tot / tc : SIMD3<Int>(150, 150, 150)
        for i in 0..<verts.count {
            let q = cnt[i] > 0 ? sum[i] / cnt[i] : avg
            mesh.colors[i] = SIMD3<UInt8>(UInt8(q.x), UInt8(q.y), UInt8(q.z))
        }

        // Kullanılmayan kareleri at, indeksleri sıkıştır
        var map = [Int: Int]()
        var images: [Data] = []
        for k in 0..<kfs.count where !buckets[k].isEmpty { map[k] = images.count; images.append(leveled[k]) }
        for i in 0..<nf where triKF[i] >= 0 { triKF[i] = Int16(map[Int(triKF[i])] ?? -1) }
        return TexSource(triKF: triKF, triUV: triUV, images: images)
    }
}
