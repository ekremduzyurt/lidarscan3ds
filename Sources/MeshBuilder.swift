import ARKit
import SceneKit
import Metal

extension ARGeometrySource {
    func vec3(_ i: Int) -> SIMD3<Float> {
        let p = buffer.contents().advanced(by: offset + stride * i)
        return SIMD3(p.loadUnaligned(fromByteOffset: 0, as: Float.self),
                     p.loadUnaligned(fromByteOffset: 4, as: Float.self),
                     p.loadUnaligned(fromByteOffset: 8, as: Float.self))
    }
    func u8(_ i: Int) -> UInt8 {
        buffer.contents().advanced(by: offset + stride * i).loadUnaligned(fromByteOffset: 0, as: UInt8.self)
    }
}

extension ARGeometryElement {
    func tri(_ i: Int) -> SIMD3<UInt32> {
        let p = buffer.contents().advanced(by: indexCountPerPrimitive * bytesPerIndex * i)
        let b = bytesPerIndex
        func rd(_ o: Int) -> UInt32 {
            b == 2 ? UInt32(p.loadUnaligned(fromByteOffset: o, as: UInt16.self))
                   : p.loadUnaligned(fromByteOffset: o, as: UInt32.self)
        }
        return SIMD3(rd(0), rd(b), rd(2 * b))
    }
}

enum MeshBuilder {
    /// Uzaklığa göre renk: yakın kırmızı → sarı → yeşil → uzak beyazımsı.
    static func ramp(_ d: Float) -> SIMD3<Float> {
        let stops: [(Float, SIMD3<Float>)] = [
            (0.0, SIMD3<Float>(1.0, 0.1, 0.1)),
            (1.2, SIMD3<Float>(1.0, 0.85, 0.1)),
            (2.5, SIMD3<Float>(0.2, 1.0, 0.25)),
            (4.0, SIMD3<Float>(0.95, 1.0, 0.95))]
        if d <= stops[0].0 { return stops[0].1 }
        for i in 1..<stops.count where d <= stops[i].0 {
            let t = (d - stops[i - 1].0) / (stops[i].0 - stops[i - 1].0)
            return stops[i - 1].1 + (stops[i].1 - stops[i - 1].1) * t
        }
        return stops[stops.count - 1].1
    }

    /// Canlı tel ağ: çizgi rengi kameraya uzaklığı gösterir.
    static func overlay(_ a: ARMeshAnchor, cam: SIMD3<Float>) -> SCNGeometry {
        let g = a.geometry
        let v = g.vertices
        let n = v.count
        let vsrc = SCNGeometrySource(buffer: v.buffer, vertexFormat: v.format, semantic: .vertex,
                                     vertexCount: n, dataOffset: v.offset, dataStride: v.stride)
        var cd = [Float](repeating: 1, count: n * 4)
        for i in 0..<n {
            let p = g.vertices.vec3(i)
            let w = a.transform * SIMD4<Float>(p.x, p.y, p.z, 1)
            let d = simd_length(SIMD3<Float>(w.x, w.y, w.z) - cam)
            let c = ramp(d)
            cd[i * 4] = c.x; cd[i * 4 + 1] = c.y; cd[i * 4 + 2] = c.z
        }
        let cdata = cd.withUnsafeBufferPointer { Data(buffer: $0) }
        let csrc = SCNGeometrySource(data: cdata, semantic: .color, vectorCount: n,
                                     usesFloatComponents: true, componentsPerVector: 4,
                                     bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        let f = g.faces
        let data = Data(bytes: f.buffer.contents(), count: f.count * f.indexCountPerPrimitive * f.bytesPerIndex)
        let el = SCNGeometryElement(data: data, primitiveType: .triangles,
                                    primitiveCount: f.count, bytesPerIndex: f.bytesPerIndex)
        let geo = SCNGeometry(sources: [vsrc, csrc], elements: [el])
        let m = SCNMaterial()
        m.diffuse.contents = UIColor.white
        m.lightingModel = .constant
        m.fillMode = .lines
        m.isDoubleSided = true
        m.writesToDepthBuffer = false
        geo.materials = [m]
        return geo
    }

    /// Köşe renkli geometri (eski kayıtlar için yedek).
    static func colored(_ m: MergedMesh) -> SCNGeometry {
        let vsrc = SCNGeometrySource(vertices: m.vertices.map { SCNVector3($0.x, $0.y, $0.z) })
        var cd = [Float](); cd.reserveCapacity(m.colors.count * 4)
        for c in m.colors { cd += [Float(c.x) / 255, Float(c.y) / 255, Float(c.z) / 255, 1] }
        let cdata = cd.withUnsafeBufferPointer { Data(buffer: $0) }
        let csrc = SCNGeometrySource(data: cdata, semantic: .color, vectorCount: m.colors.count,
                                     usesFloatComponents: true, componentsPerVector: 4,
                                     bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        var idx = [UInt32](); idx.reserveCapacity(m.triangles.count * 3)
        for t in m.triangles { idx += [t.x, t.y, t.z] }
        let el = SCNGeometryElement(indices: idx, primitiveType: .triangles)
        let geo = SCNGeometry(sources: [vsrc, csrc], elements: [el])
        let mat = SCNMaterial()
        mat.diffuse.contents = UIColor.white
        mat.lightingModel = .constant
        mat.isDoubleSided = true
        geo.materials = [mat]
        return geo
    }

    /// Fotoğraf dokulu model: her kare için ayrı parça.
    static func texturedNode(_ m: MergedMesh, _ t: TexSource, doubleSided: Bool) -> SCNNode {
        let root = SCNNode()
        var buckets: [Int: [Int]] = [:]
        for i in 0..<t.triKF.count where i < m.triangles.count { buckets[Int(t.triKF[i]), default: []].append(i) }
        for (k, tris) in buckets {
            var pos: [SCNVector3] = []; pos.reserveCapacity(tris.count * 3)
            var uv: [CGPoint] = []; uv.reserveCapacity(tris.count * 3)
            for i in tris {
                let tr = m.triangles[i]
                let vi = [Int(tr.x), Int(tr.y), Int(tr.z)]
                for j in 0..<3 {
                    let v = m.vertices[vi[j]]
                    pos.append(SCNVector3(v.x, v.y, v.z))
                    let q = t.triUV[i * 3 + j]
                    // Kayıtta v = 1 - py/h (alt-sol köken); SceneKit üst-sol köken bekler.
                    uv.append(CGPoint(x: CGFloat(q.x), y: CGFloat(1 - q.y)))
                }
            }
            let idx = (0..<pos.count).map { UInt32($0) }
            let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: pos),
                                            SCNGeometrySource(textureCoordinates: uv)],
                                  elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.isDoubleSided = doubleSided
            var image: UIImage?
            if k >= 0, k < t.images.count {
                image = UIImage(data: t.images[k])
                if t.images.count > 80, let full = image {
                    let s = 768 / max(full.size.width, 1)
                    if s < 1 { image = full.preparingThumbnail(of: CGSize(width: 768, height: full.size.height * s)) ?? full }
                }
            }
            if let img = image {
                mat.diffuse.contents = img
                mat.diffuse.wrapS = .clamp; mat.diffuse.wrapT = .clamp
                mat.diffuse.mipFilter = .linear; mat.diffuse.minificationFilter = .linear; mat.diffuse.magnificationFilter = .linear
            } else {
                mat.diffuse.contents = UIColor(white: 0.55, alpha: 1)
            }
            geo.materials = [mat]
            root.addChildNode(SCNNode(geometry: geo))
        }
        return root
    }

    static func previewScene(_ m: MergedMesh, _ t: TexSource?) -> SCNScene {
        let scene = SCNScene()
        scene.background.contents = UIColor(white: 0.12, alpha: 1)
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var mx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for v in m.vertices { mn = simd_min(mn, v); mx = simd_max(mx, v) }
        let c = (mn + mx) / 2
        let holder = SCNNode()
        let content: SCNNode
        if let t = t { content = texturedNode(m, t, doubleSided: false) } else { content = SCNNode(geometry: colored(m)) }
        content.position = SCNVector3(-c.x, -c.y, -c.z)
        holder.addChildNode(content)
        holder.name = "content"
        scene.rootNode.addChildNode(holder)
        let r = max(max(mx.x - mn.x, mx.y - mn.y), mx.z - mn.z)
        let cam = SCNNode(); cam.name = "cam"
        cam.camera = SCNCamera(); cam.camera?.zNear = 0.01; cam.camera?.zFar = 1000
        cam.position = SCNVector3(0, r * 0.95, r * 0.8)
        cam.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cam)
        return scene
    }

    /// 0: tek yüz, 1: çift yüz, 2: ters yüz
    static func setCull(_ scene: SCNScene, mode: Int) {
        scene.rootNode.enumerateHierarchy { node, _ in
            node.geometry?.materials.forEach { mt in
                mt.isDoubleSided = (mode == 1)
                mt.cullMode = (mode == 2) ? .front : .back
            }
        }
    }

    static func thumbnail(_ m: MergedMesh, _ t: TexSource?, size: CGSize = CGSize(width: 600, height: 450)) -> UIImage? {
        guard let dev = MTLCreateSystemDefaultDevice() else { return nil }
        let scene = previewScene(m, t)
        let r = SCNRenderer(device: dev, options: nil)
        r.scene = scene
        r.pointOfView = scene.rootNode.childNode(withName: "cam", recursively: false)
        return r.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }
}
