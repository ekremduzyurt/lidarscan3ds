import Foundation
import SceneKit
import simd
import UIKit

enum ExportKind: String, CaseIterable, Identifiable {
    case usdz, pdf, dxf, ply, obj, stl
    var id: String { rawValue }
}

enum Exporter {
    static func make(_ kind: ExportKind, _ d: ScanData) throws -> URL {
        guard !d.mesh.triangles.isEmpty else {
            throw NSError(domain: "Export", code: 1, userInfo: [NSLocalizedDescriptionKey: "Önce bir tarama yapın."])
        }
        let safe = d.name.isEmpty ? "oda" : d.name.replacingOccurrences(of: "/", with: "-")
        let url = ScanStore.tmpDir.appendingPathComponent("\(safe)_\(Int(Date().timeIntervalSince1970)).\(kind.rawValue)")
        switch kind {
        case .usdz:
            let scene = SCNScene()
            if let t = d.tex { scene.rootNode.addChildNode(MeshBuilder.texturedNode(d.mesh, t, doubleSided: true)) }
            else { scene.rootNode.addChildNode(SCNNode(geometry: MeshBuilder.colored(d.mesh))) }
            guard scene.write(to: url, options: nil, delegate: nil, progressHandler: nil) else {
                throw NSError(domain: "Export", code: 2, userInfo: [NSLocalizedDescriptionKey: "USDZ oluşturulamadı."])
            }
        case .pdf: try pdf(d).write(to: url)
        case .dxf: try dxf(d.analysis).write(to: url, atomically: true, encoding: .utf8)
        case .ply: try ply(d.mesh).write(to: url)
        case .obj: try obj(d.mesh).write(to: url, atomically: true, encoding: .utf8)
        case .stl: try stl(d.mesh).write(to: url)
        }
        return url
    }

    // Z-yukarı, seçilen birim
    private static func tf(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3<Float>(v.x, -v.z, v.y) * Units.exportScale }

    static func ply(_ m: MergedMesh) -> Data {
        let h = "ply\nformat binary_little_endian 1.0\nelement vertex \(m.vertices.count)\nproperty float x\nproperty float y\nproperty float z\nproperty uchar red\nproperty uchar green\nproperty uchar blue\nelement face \(m.triangles.count)\nproperty list uchar int vertex_indices\nend_header\n"
        var d = Data(h.utf8)
        d.reserveCapacity(d.count + m.vertices.count * 15 + m.triangles.count * 13)
        for i in 0..<m.vertices.count {
            let p = tf(m.vertices[i])
            var f: [Float] = [p.x, p.y, p.z]
            f.withUnsafeBytes { d.append(contentsOf: $0) }
            d.append(contentsOf: [m.colors[i].x, m.colors[i].y, m.colors[i].z])
        }
        for t in m.triangles {
            d.append(3)
            var ix: [Int32] = [Int32(t.x), Int32(t.y), Int32(t.z)]
            ix.withUnsafeBytes { d.append(contentsOf: $0) }
        }
        return d
    }

    static func obj(_ m: MergedMesh) -> String {
        var lines: [String] = ["# LiDARScan3D (Z-up, vertex colors)"]
        lines.reserveCapacity(m.vertices.count + m.triangles.count + 1)
        for i in 0..<m.vertices.count {
            let p = tf(m.vertices[i]); let c = m.colors[i]
            lines.append(String(format: "v %.4f %.4f %.4f %.3f %.3f %.3f", Double(p.x), Double(p.y), Double(p.z),
                                Double(c.x) / 255, Double(c.y) / 255, Double(c.z) / 255))
        }
        for t in m.triangles { lines.append("f \(t.x + 1) \(t.y + 1) \(t.z + 1)") }
        return lines.joined(separator: "\n")
    }

    static func stl(_ m: MergedMesh) -> Data {
        var d = Data(count: 80)
        var n = UInt32(m.triangles.count)
        d.append(Data(bytes: &n, count: 4))
        let v = m.vertices.map { tf($0) }
        func put(_ f: Float) { var x = f; d.append(Data(bytes: &x, count: 4)) }
        for t in m.triangles {
            let a = v[Int(t.x)], b = v[Int(t.y)], c = v[Int(t.z)]
            var nrm = simd_normalize(simd_cross(b - a, c - a))
            if nrm.x.isNaN { nrm = SIMD3<Float>(0, 0, 1) }
            for p in [nrm, a, b, c] { put(p.x); put(p.y); put(p.z) }
            d.append(contentsOf: [0, 0])
        }
        return d
    }

    static func dxf(_ a: Analysis) -> String {
        let s = Units.exportScale
        func f(_ v: Float) -> String { String(format: "%.3f", Double(v)) }
        var o = "0\nSECTION\n2\nENTITIES\n"
        func line(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, _ layer: String) {
            o += "0\nLINE\n8\n\(layer)\n10\n\(f(x1 * s))\n20\n\(f(-y1 * s))\n30\n0.0\n11\n\(f(x2 * s))\n21\n\(f(-y2 * s))\n31\n0.0\n"
        }
        for w in a.walls { line(w.x1, w.y1, w.x2, w.y2, a.isObject ? "NESNE" : "DUVAR") }
        for w in a.doors { line(w.x1, w.y1, w.x2, w.y2, "KAPI") }
        for w in a.windows { line(w.x1, w.y1, w.x2, w.y2, "PENCERE") }
        for b in a.objects {
            let x0 = b.cx - b.w / 2, x1 = b.cx + b.w / 2, y0 = b.cy - b.d / 2, y1 = b.cy + b.d / 2
            line(x0, y0, x1, y0, "NESNE"); line(x1, y0, x1, y1, "NESNE")
            line(x1, y1, x0, y1, "NESNE"); line(x0, y1, x0, y0, "NESNE")
        }
        o += "0\nENDSEC\n0\nEOF\n"
        return o
    }

    static func lines(_ d: ScanData) -> [String] {
        let a = d.analysis
        if a.isObject {
            return ["Boy: \(Units.len(a.length))", "En: \(Units.len(a.width))", "Yükseklik: \(Units.len(a.height))"]
        }
        var out: [String] = []
        for (i, w) in a.walls.enumerated() { out.append("Duvar \(i + 1): \(Units.len(w.length)) × \(Units.len(w.height))") }
        for (i, w) in a.windows.enumerated() { out.append("Pencere \(i + 1): \(Units.len(w.length)) × \(Units.len(w.height))") }
        for (i, w) in a.doors.enumerated() { out.append("Kapı \(i + 1): \(Units.len(w.length)) × \(Units.len(w.height))") }
        for (i, o) in a.objects.enumerated() { out.append("\(o.kind) \(i + 1): \(Units.len(o.w)) × \(Units.len(o.d)) × \(Units.len(o.h))") }
        return out
    }

    static func pdf(_ d: ScanData) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let a = d.analysis
        return UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            ctx.beginPage()
            var y: CGFloat = 40
            func text(_ s: String, _ size: CGFloat, bold: Bool = false) {
                if y > 800 { ctx.beginPage(); y = 40 }
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular),
                    .foregroundColor: UIColor.black]
                (s as NSString).draw(at: CGPoint(x: 40, y: y), withAttributes: attrs)
                y += size + 8
            }
            text(d.name, 28, bold: true)
            text(DateFormatter.localizedString(from: d.date, dateStyle: .medium, timeStyle: .short), 11)
            if a.isObject {
                text("\(a.summary)  ·  Taban alanı \(Units.smallArea(a.area))", 15, bold: true)
            } else {
                text("\(Units.dims(a.length, a.width))  ·  \(Units.area(a.area))  ·  Yükseklik \(Units.len(a.height))", 15, bold: true)
                text("\(a.walls.count) duvar · \(a.windows.count) pencere · \(a.doors.count) kapı · \(a.objects.count) nesne", 12)
            }
            y += 6
            let g = ctx.cgContext
            g.saveGState(); g.translateBy(x: 40, y: y)
            PlanRenderer.draw(a, g, CGSize(width: 515, height: 515))
            g.restoreGState()
            y += 530
            text("Ölçüler", 14, bold: true)
            for l in lines(d) { text(l, 11) }
            text("Product by Ekrem DÜZYURT", 9)
        }
    }
}
