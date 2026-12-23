import Foundation
import simd

/// Nesne taraması: birleşik ağdan yalnızca seçilen nesneyi ayıklar (masa, zemin ve çevre atılır).
enum ObjectCropper {
    struct Cropped {
        var mesh: MergedMesh
        var supportY: Float
        var supportFound: Bool
    }

    static func crop(_ m: MergedMesh, center c0: SIMD3<Float>, radius R: Float) -> Cropped? {
        let nf = m.triangles.count
        guard nf > 0 else { return nil }
        var cent = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: nf)
        var nrm = [SIMD3<Float>](repeating: SIMD3<Float>(0, 1, 0), count: nf)
        var ar = [Float](repeating: 0, count: nf)
        for i in 0..<nf {
            let t = m.triangles[i]
            let a = m.vertices[Int(t.x)], b = m.vertices[Int(t.y)], c = m.vertices[Int(t.z)]
            let cr = simd_cross(b - a, c - a)
            let l = simd_length(cr)
            ar[i] = 0.5 * l
            if l > 1e-12 { nrm[i] = cr / l }
            cent[i] = (a + b + c) / 3
        }

        let hcap: Float = min(1.2, max(0.4, 3 * R))     // destek yüzeyinden itibaren en çok bu kadar yukarı alınır
        var c = c0
        var supportY = c0.y - 0.05
        var found = false

        for _ in 0..<3 {
            // 1) Destek yüzeyi (masa/zemin): nesnenin çevresindeki halkada en geniş yukarı bakan yüzey
            let lo = c.y - 0.7
            let binW: Float = 0.01
            let nb = 80
            var hist = [Float](repeating: 0, count: nb)
            for i in 0..<nf where nrm[i].y > 0.85 {
                let p = cent[i]
                let d = hypot(p.x - c.x, p.z - c.z)
                if d < 0.5 * R || d > 1.8 * R { continue }
                let b = Int((p.y - lo) / binW)
                if b >= 0 && b < nb { hist[b] += ar[i] }
            }
            var bestB = -1
            var bestS: Float = 0
            for b in 0..<nb {
                let left: Float = b > 0 ? hist[b - 1] : 0
                let right: Float = b + 1 < nb ? hist[b + 1] : 0
                let low: Float = 1 + 0.5 * (1 - Float(b) / Float(nb))   // alçak yüzeyi (masa) hafifçe tercih et
                let s = (hist[b] + left + right) * low
                if s > bestS { bestS = s; bestB = b }
            }
            if bestB >= 0 && bestS > 0.01 {
                let yc = lo + (Float(bestB) + 0.5) * binW
                var sy: Float = 0
                var sa: Float = 0
                for i in 0..<nf where nrm[i].y > 0.85 {
                    let p = cent[i]
                    let d = hypot(p.x - c.x, p.z - c.z)
                    if d < 0.5 * R || d > 1.8 * R || abs(p.y - yc) > 0.02 { continue }
                    sy += p.y * ar[i]
                    sa += ar[i]
                }
                supportY = sa > 0 ? sy / sa : yc
                found = true
            } else {
                found = false
                var ys: [Float] = []
                for i in 0..<nf {
                    let p = cent[i]
                    if hypot(p.x - c.x, p.z - c.z) < R && p.y > c.y - 0.7 && p.y < c.y + 0.3 { ys.append(p.y) }
                }
                if ys.count < 10 { return nil }
                ys.sort()
                supportY = ys[ys.count / 20]
            }

            // 2) Merkezi, nesne yüzeylerinin ağırlık merkezine doğru kaydır
            var sx: Float = 0
            var sz: Float = 0
            var sw: Float = 0
            for i in 0..<nf {
                let p = cent[i]
                if p.y < supportY + 0.03 || p.y > supportY + hcap { continue }
                if hypot(p.x - c.x, p.z - c.z) > R { continue }
                sx += p.x * ar[i]
                sz += p.z * ar[i]
                sw += ar[i]
            }
            if sw > 0.005 {
                c.x = sx / sw
                c.z = sz / sw
                let dx = c.x - c0.x, dz = c.z - c0.z
                let dl = hypot(dx, dz)
                if dl > 0.6 * R {
                    c.x = c0.x + dx / dl * 0.6 * R
                    c.z = c0.z + dz / dl * 0.6 * R
                }
            }
        }

        // 3) Silindir içinde, destek yüzeyinin üstündeki üçgenler
        var cand: [Int] = []
        for i in 0..<nf {
            let p = cent[i]
            if hypot(p.x - c.x, p.z - c.z) > R { continue }
            let h = p.y - supportY
            if h < 0.012 || h > hcap { continue }
            if nrm[i].y > 0.9 && h < 0.025 { continue }          // masa yüzeyinin gürültüsü
            cand.append(i)
        }
        if cand.count < 20 { return nil }

        // 4) Birbirine bağlı parçalar: en büyüğünü (ve büyüğe yakın olanları) tut
        let comps = Analyzer.components(cand, cent, cell: 0.06)
        var areas: [Float] = []
        for comp in comps {
            var a: Float = 0
            for i in comp { a += ar[i] }
            areas.append(a)
        }
        guard let mx = areas.max(), mx > 0.003 else { return nil }
        var keep: [Int] = []
        for (k, comp) in comps.enumerated() where areas[k] >= 0.25 * mx { keep += comp }
        if keep.count < 20 { return nil }
        keep.sort()

        // 5) Yeni ağ
        var out = MergedMesh()
        var remap = [Int32](repeating: -1, count: m.vertices.count)
        for i in keep {
            let t = m.triangles[i]
            var idx: [UInt32] = []
            for v in [Int(t.x), Int(t.y), Int(t.z)] {
                if remap[v] < 0 {
                    remap[v] = Int32(out.vertices.count)
                    out.vertices.append(m.vertices[v])
                    out.colors.append(m.colors[v])
                }
                idx.append(UInt32(remap[v]))
            }
            out.triangles.append(SIMD3<UInt32>(idx[0], idx[1], idx[2]))
            out.faceClass.append(i < m.faceClass.count ? m.faceClass[i] : 0)
        }
        return Cropped(mesh: out, supportY: supportY, supportFound: found)
    }

    /// Nesne ölçüleri: en küçük alanlı yatay dikdörtgen (boy × en) ve yükseklik.
    /// Dikdörtgen "duvar" olarak yazılır; böylece üstten plan, ölçüm aracı, PDF ve DXF aynen çalışır.
    static func analysis(_ m: MergedMesh, supportY: Float, supportFound: Bool) -> Analysis {
        var res = Analysis()
        res.kind = "object"
        guard !m.vertices.isEmpty else { return res }

        var bestArea = Float.greatestFiniteMagnitude
        var u0: Float = 0, u1: Float = 0, v0: Float = 0, v1: Float = 0
        for step in 0..<30 {
            let phi = Float(step) * 3 * Float.pi / 180
            let cp = cos(phi), sp = sin(phi)
            var mnU = Float.greatestFiniteMagnitude, mxU = -Float.greatestFiniteMagnitude
            var mnV = Float.greatestFiniteMagnitude, mxV = -Float.greatestFiniteMagnitude
            for v in m.vertices {
                let u = v.x * cp + v.z * sp
                let w = -v.x * sp + v.z * cp
                mnU = min(mnU, u); mxU = max(mxU, u)
                mnV = min(mnV, w); mxV = max(mxV, w)
            }
            let a = (mxU - mnU) * (mxV - mnV)
            if a < bestArea { bestArea = a; u0 = mnU; u1 = mxU; v0 = mnV; v1 = mxV }
        }
        let du = u1 - u0, dv = v1 - v0

        var y0 = Float.greatestFiniteMagnitude, y1 = -Float.greatestFiniteMagnitude
        for v in m.vertices { y0 = min(y0, v.y); y1 = max(y1, v.y) }
        let base = min(y0, supportY)

        res.length = max(du, dv)
        res.width = min(du, dv)
        res.height = max(0, y1 - base)
        res.area = du * dv
        res.perimeter = 2 * (du + dv)
        var warns: [String] = []
        if max(du, max(dv, res.height)) < 0.10 {
            warns.append("Nesne 10 cm'den küçük: LiDAR ağı kaba olduğundan ölçü ve yüzey hatalı olabilir.")
        }
        if !supportFound {
            warns.append("Masa/zemin yüzeyi net bulunamadı: alt kısım ve yükseklik hatalı olabilir. Nesnenin çevresindeki masayı da biraz tarayın.")
        }
        res.warnings = warns.isEmpty ? nil : warns
        res.walls = [
            Seg(x1: u0, y1: v0, x2: u1, y2: v0, h0: base, h1: y1),
            Seg(x1: u1, y1: v0, x2: u1, y2: v1, h0: base, h1: y1),
            Seg(x1: u1, y1: v1, x2: u0, y2: v1, h0: base, h1: y1),
            Seg(x1: u0, y1: v1, x2: u0, y2: v0, h0: base, h1: y1)
        ]
        return res
    }
}
