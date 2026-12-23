import Foundation
import simd
import UIKit

struct MergedMesh {
    var vertices: [SIMD3<Float>] = []
    var colors: [SIMD3<UInt8>] = []
    var triangles: [SIMD3<UInt32>] = []
    var faceClass: [UInt8] = []
}

extension MergedMesh {
    /// Sıkıştırılmış ikili format (diskte az yer kaplar).
    func encoded() -> Data {
        var d = Data()
        var nv = UInt32(vertices.count)
        var nt = UInt32(triangles.count)
        d.append(Data(bytes: &nv, count: 4))
        d.append(Data(bytes: &nt, count: 4))
        var f = [Float](); f.reserveCapacity(vertices.count * 3)
        for v in vertices { f.append(v.x); f.append(v.y); f.append(v.z) }
        f.withUnsafeBytes { d.append(contentsOf: $0) }
        var c = [UInt8](); c.reserveCapacity(colors.count * 3)
        for x in colors { c.append(x.x); c.append(x.y); c.append(x.z) }
        d.append(contentsOf: c)
        var ix = [UInt32](); ix.reserveCapacity(triangles.count * 3)
        for t in triangles { ix.append(t.x); ix.append(t.y); ix.append(t.z) }
        ix.withUnsafeBytes { d.append(contentsOf: $0) }
        d.append(contentsOf: faceClass)
        if let z = try? (d as NSData).compressed(using: .lzfse) { return z as Data }
        return d
    }

    static func decode(_ data: Data) -> MergedMesh? {
        var raw = data
        if let u = try? (data as NSData).decompressed(using: .lzfse) { raw = u as Data }
        guard raw.count >= 8 else { return nil }
        let total = raw.count
        return raw.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> MergedMesh? in
            let nv = Int(p.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            let nt = Int(p.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            let need = 8 + nv * 12 + nv * 3 + nt * 12 + nt
            guard total >= need else { return nil }
            var m = MergedMesh()
            var o = 8
            m.vertices.reserveCapacity(nv)
            for _ in 0..<nv {
                let x = p.loadUnaligned(fromByteOffset: o, as: Float.self)
                let y = p.loadUnaligned(fromByteOffset: o + 4, as: Float.self)
                let z = p.loadUnaligned(fromByteOffset: o + 8, as: Float.self)
                m.vertices.append(SIMD3<Float>(x, y, z)); o += 12
            }
            for _ in 0..<nv {
                m.colors.append(SIMD3<UInt8>(p[o], p[o + 1], p[o + 2])); o += 3
            }
            for _ in 0..<nt {
                let a = p.loadUnaligned(fromByteOffset: o, as: UInt32.self)
                let b = p.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self)
                let c = p.loadUnaligned(fromByteOffset: o + 8, as: UInt32.self)
                m.triangles.append(SIMD3<UInt32>(a, b, c)); o += 12
            }
            for _ in 0..<nt { m.faceClass.append(p[o]); o += 1 }
            return m
        }
    }
}

enum ScanMode: String, Identifiable {
    case room, object
    var id: String { rawValue }
}

/// Plan koordinatları: duvarlara hizalı döndürülmüş düzlem (metre).
struct Seg: Codable, Identifiable {
    var id = UUID()
    var x1: Float, y1: Float, x2: Float, y2: Float
    var h0: Float, h1: Float
    var length: Float { hypot(x2 - x1, y2 - y1) }
    var height: Float { max(0, h1 - h0) }
}

struct Obj: Codable, Identifiable {
    var id = UUID()
    var kind: String
    var cx: Float, cy: Float
    var w: Float, d: Float, h: Float
}

struct Analysis: Codable {
    var length: Float = 0
    var width: Float = 0
    var height: Float = 0
    var area: Float = 0
    var perimeter: Float = 0
    var walls: [Seg] = []
    var windows: [Seg] = []
    var doors: [Seg] = []
    var objects: [Obj] = []
    var kind: String? = nil          // nil/"room": mahal, "object": nesne
    var warnings: [String]? = nil    // tarama sonrası kalite uyarıları
    var texCoverage: Float? = nil    // dokulu üçgen oranı (0...1)
    var keyframes: Int? = nil        // alınan renk karesi sayısı

    func bounds() -> (minX: Float, minY: Float, maxX: Float, maxY: Float) {
        var xs: [Float] = [], ys: [Float] = []
        for s in walls + doors + windows { xs += [s.x1, s.x2]; ys += [s.y1, s.y2] }
        for o in objects { xs += [o.cx - o.w / 2, o.cx + o.w / 2]; ys += [o.cy - o.d / 2, o.cy + o.d / 2] }
        guard let a = xs.min(), let b = xs.max(), let c = ys.min(), let d = ys.max() else { return (0, 0, 1, 1) }
        return (a, c, b, d)
    }
}

extension Analysis {
    var isObject: Bool { kind == "object" }
    /// Liste ve başlıklarda gösterilen kısa özet.
    var summary: String {
        if isObject { return "\(Units.num(length)) × \(Units.num(width)) × \(Units.num(height)) \(Units.suffix)" }
        return "\(Units.dims(length, width)) · \(Units.area(area))"
    }
}

struct ScanData {
    var id: String?
    var name: String
    var date: Date
    var mesh: MergedMesh
    var analysis: Analysis
    var tex: TexSource? = nil
}

struct ScanMeta: Codable, Identifiable {
    var id: String
    var name: String
    var date: Date
    var analysis: Analysis
}

enum Units {
    static var display: String { UserDefaults.standard.string(forKey: "unit") ?? "m" }
    static var exportScale: Float {
        switch UserDefaults.standard.string(forKey: "exportUnit") ?? "mm" {
        case "m": return 1
        case "cm": return 100
        default: return 1000
        }
    }
    static func len(_ m: Float) -> String {
        switch display {
        case "mm": return "\(Int((m * 1000).rounded())) mm"
        case "cm": return String(format: "%.1f cm", Double(m * 100))
        default: return String(format: "%.2f m", Double(m))
        }
    }
    static func num(_ m: Float) -> String {
        switch display {
        case "mm": return "\(Int((m * 1000).rounded()))"
        case "cm": return String(format: "%.1f", Double(m * 100))
        default: return String(format: "%.2f", Double(m))
        }
    }
    static var suffix: String { display }
    static func dims(_ l: Float, _ w: Float) -> String { "\(num(l)) × \(num(w)) \(suffix)" }
    static func area(_ a: Float) -> String { String(format: "%.1f m²", Double(a)) }
    static func smallArea(_ a: Float) -> String {
        a < 1 ? "\(Int((a * 10000).rounded())) cm²" : String(format: "%.2f m²", Double(a))
    }
}
