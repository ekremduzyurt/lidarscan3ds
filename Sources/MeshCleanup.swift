import Foundation
import simd

enum MeshCleanup {
    /// Ana yüzeye bağlı olmayan küçük, havada asılı parçaları (sahte çıkıntı, kırıntı) atar.
    static func dropIslands(_ m: MergedMesh, minArea: Float) -> MergedMesh {
        let nf = m.triangles.count
        if nf == 0 { return m }
        var cent = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: nf)
        var ar = [Float](repeating: 0, count: nf)
        for i in 0..<nf {
            let t = m.triangles[i]
            let a = m.vertices[Int(t.x)], b = m.vertices[Int(t.y)], c = m.vertices[Int(t.z)]
            ar[i] = 0.5 * simd_length(simd_cross(b - a, c - a))
            cent[i] = (a + b + c) / 3
        }
        let comps = Analyzer.components(Array(0..<nf), cent, cell: 0.12)
        var keep = [Bool](repeating: false, count: nf)
        var kept = 0
        for comp in comps {
            var a: Float = 0
            for i in comp { a += ar[i] }
            if a >= minArea {
                for i in comp { keep[i] = true }
                kept += comp.count
            }
        }
        if kept == 0 || kept == nf { return m }

        var out = MergedMesh()
        var remap = [Int32](repeating: -1, count: m.vertices.count)
        for i in 0..<nf where keep[i] {
            let t = m.triangles[i]
            var idx: [UInt32] = []
            for v in [Int(t.x), Int(t.y), Int(t.z)] {
                if remap[v] < 0 {
                    remap[v] = Int32(out.vertices.count)
                    out.vertices.append(m.vertices[v])
                    out.colors.append(v < m.colors.count ? m.colors[v] : SIMD3<UInt8>(150, 150, 150))
                }
                idx.append(UInt32(remap[v]))
            }
            out.triangles.append(SIMD3<UInt32>(idx[0], idx[1], idx[2]))
            out.faceClass.append(i < m.faceClass.count ? m.faceClass[i] : 0)
        }
        return out
    }
}
