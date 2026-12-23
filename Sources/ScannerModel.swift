import ARKit
import SceneKit
import Combine
import UIKit

final class ScannerModel: NSObject, ObservableObject, ARSCNViewDelegate, ARSessionDelegate {
    enum Phase { case ready, scanning, paused, analyzing }
    @Published var phase: Phase = .ready
    @Published var triangleCount = 0
    @Published var keyframeCount = 0
    @Published var elapsed = 0
    @Published var errorMessage: String?
    @Published var holdMessage: String?
    @Published var result: ScanData?
    @Published var objCenter: SIMD3<Float>?      // nesne modu: seçilen nesnenin dünya konumu
    @Published var objRadius: Float = 0.30       // nesne modu: alınacak alanın yarıçapı (m)
    @Published var objSides = 0                  // nesne modu: 12 yönden kaçı tarandı
    @Published var objTop = false                // nesne modu: üstten görüntü alındı mı
    private var objSectors = Set<Int>()
    private var lastHaptic: TimeInterval = 0
    let mode: ScanMode
    private var objNode: SCNNode?

    let scnView = ARSCNView(frame: .zero)
    private var anchors: [UUID: ARMeshAnchor] = [:]
    private var keyframes: [KeyFrame] = []
    private var nodes: [UUID: SCNNode] = [:]
    private let nodeLock = NSLock()
    private let work = DispatchQueue(label: "capture", qos: .userInitiated)
    private let overlayQ = DispatchQueue(label: "overlay", qos: .userInteractive)
    private var busy = false
    private var overlayBusy = false
    private var lastCaptureTime: TimeInterval = 0
    private var lastOverlayTime: TimeInterval = 0
    private var camPos = SIMD3<Float>(0, 0, 0)
    private var prevTransform: simd_float4x4?
    private var prevTime: TimeInterval = 0
    private var timer: Timer?
    private var lastConfig: ARWorldTrackingConfiguration?
    static let ciContext = CIContext()

    init(mode: ScanMode = .room) {
        self.mode = mode
        super.init()
        scnView.scene = SCNScene()
        scnView.delegate = self
        scnView.session.delegate = self
        scnView.automaticallyUpdatesLighting = false
    }

    static var isSupported: Bool { ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) }

    private var spacing: Float {
        switch UserDefaults.standard.object(forKey: "colorQuality") as? Int ?? 1 {
        case 0: return 0.35
        case 2: return 0.15
        default: return 0.25
        }
    }

    // MARK: Kontroller
    func start() {
        guard Self.isSupported else { errorMessage = "Bu cihazda LiDAR yok."; return }
        let c = ARWorldTrackingConfiguration()
        c.sceneReconstruction = ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
            ? .meshWithClassification : .mesh
        var semantics: ARConfiguration.FrameSemantics = []
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            semantics.insert(.sceneDepth)
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            semantics.insert(.smoothedSceneDepth)
        }
        c.frameSemantics = semantics
        c.isAutoFocusEnabled = true
        lastConfig = c
        anchors.removeAll(); keyframes.removeAll()
        nodeLock.lock(); nodes.removeAll(); nodeLock.unlock()
        triangleCount = 0; keyframeCount = 0; elapsed = 0; result = nil
        objCenter = nil; updateObjNode()
        objSectors.removeAll(); objSides = 0; objTop = false
        scnView.session.run(c, options: [.resetTracking, .removeExistingAnchors])
        phase = .scanning; startTimer()
    }

    func pause() { scnView.session.pause(); phase = .paused; holdMessage = nil; stopTimer() }

    func resume() {
        if let c = lastConfig { scnView.session.run(c) }
        phase = .scanning; startTimer()
    }

    func finish() {
        guard phase == .scanning || phase == .paused else { return }
        scnView.session.pause(); stopTimer(); phase = .analyzing; holdMessage = nil
        finishWhenCaptureIsIdle()
    }

    /// Bitir'e dokunma ile son kare JPEG/depth kopyasının bitişi arasındaki yarışı önler.
    private func finishWhenCaptureIsIdle() {
        guard phase == .analyzing else { return }
        if busy {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                self?.finishWhenCaptureIsIdle()
            }
            return
        }
        var snap = Array(anchors.values)
        let kfs = keyframes
        let mode = self.mode, center = objCenter, radius = objRadius
        let sides = objSides, top = objTop
        if mode == .object, let c = center {
            snap = snap.filter {
                let p = $0.transform.columns.3
                return simd_distance(SIMD3<Float>(p.x, p.y, p.z), c) < 4
            }
        }
        let list = snap
        DispatchQueue.global(qos: .userInitiated).async {
            var mesh = Self.merge(list)
            var tex: TexSource?
            var an: Analysis
            if mode == .object {
                guard let c = center, let cr = ObjectCropper.crop(mesh, center: c, radius: radius) else {
                    DispatchQueue.main.async {
                        self.errorMessage = "Nesne ayıklanamadı. Nesneyi seçip etrafında yavaşça dönerek tekrar deneyin."
                        self.phase = .paused
                    }
                    return
                }
                mesh = cr.mesh
                mesh = TSDFPoissonReconstructor.reconstruct(mesh, frames: kfs, mode: .object)
                an = ObjectCropper.analysis(mesh, supportY: cr.supportY, supportFound: cr.supportFound)
                Texturer.depthTolScale = 0.6
                tex = Texturer.build(&mesh, kfs)
                Texturer.depthTolScale = 1
            } else {
                an = Analyzer.analyze(mesh)                              // ölçüler ham ağdan hesaplanır
                mesh = MeshCleanup.dropIslands(mesh, minArea: 0.15)      // havada asılı kırıntıları at
                mesh = TSDFPoissonReconstructor.reconstruct(mesh, frames: kfs, mode: .room)
                tex = Texturer.build(&mesh, kfs)
            }
            // Kalite raporu
            var warns = an.warnings ?? []
            let total = max(1, mesh.triangles.count)
            var cov: Float = 0
            if let t = tex { cov = Float(t.triKF.filter { $0 >= 0 }.count) / Float(total) }
            if cov < 0.6 {
                warns.append("Yüzeylerin yaklaşık %\(Int((1 - cov) * 100))'i dokusuz (gri) kaldı. Işığı artırın, daha yavaş ve daha çok açıdan tarayın.")
            }
            if kfs.count < (mode == .object ? 6 : 10) {
                warns.append("Yalnızca \(kfs.count) renk karesi alındı: renk kalitesi düşük olabilir. Daha yavaş gezip tekrar tarayın.")
            }
            if mode == .object {
                if sides < 8 { warns.append("Nesnenin yalnızca \(sides)/12 yönü tarandı: eksik yüzeyler boş kalabilir.") }
                if !top { warns.append("Üst yüzey taranmadı: nesnenin üstünden de geçin.") }
            }
            an.texCoverage = cov
            an.keyframes = kfs.count
            an.warnings = warns.isEmpty ? nil : warns
            let finalMesh = mesh
            let finalTex = tex
            let finalAn = an
            DispatchQueue.main.async {
                if finalMesh.triangles.count < (mode == .object ? 30 : 200) {
                    self.errorMessage = "Yeterli veri yok. Biraz daha gezip tekrar deneyin."
                    self.phase = .paused; return
                }
                self.result = ScanData(id: nil, name: mode == .object ? "Nesne" : "Oda", date: Date(),
                                       mesh: finalMesh, analysis: finalAn, tex: finalTex)
                self.anchors.removeAll(); self.keyframes.removeAll()
            }
        }
    }

    // MARK: Nesne seçimi (yalnızca nesne modu)
    func setRadius(_ r: Float) {
        objRadius = r
        updateObjNode()
    }

    /// Ekranın ortasındaki noktayı tarama ağında bulur ve nesnenin konumu olarak işaretler.
    func pickObject() {
        guard mode == .object, let frame = scnView.session.currentFrame else { return }
        let t = frame.camera.transform
        let o = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let f = -SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        let snap = Array(anchors.values)
        errorMessage = nil
        work.async { [weak self] in
            let m = Self.merge(snap)
            var best = Float.greatestFiniteMagnitude
            for tri in m.triangles {
                if let d = Self.rayHit(o, f, m.vertices[Int(tri.x)], m.vertices[Int(tri.y)], m.vertices[Int(tri.z)]), d < best {
                    best = d
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if best < 3 {
                    self.objCenter = o + f * best
                    self.keyframes.removeAll(); self.keyframeCount = 0
                    self.objSectors.removeAll(); self.objSides = 0; self.objTop = false
                    self.errorMessage = nil
                    self.updateObjNode()
                } else {
                    self.errorMessage = "Nesne bulunamadı. Nesneye yaklaşıp ekranın ortasına alın."
                }
            }
        }
    }

    static func rayHit(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float? {
        let e1 = b - a, e2 = c - a
        let p = simd_cross(d, e2)
        let det = simd_dot(e1, p)
        if abs(det) < 1e-8 { return nil }
        let inv = 1 / det
        let s = o - a
        let u = simd_dot(s, p) * inv
        if u < 0 || u > 1 { return nil }
        let q = simd_cross(s, e1)
        let v = simd_dot(d, q) * inv
        if v < 0 || u + v > 1 { return nil }
        let t = simd_dot(e2, q) * inv
        return t > 0.05 ? t : nil
    }

    /// Alınacak alanı gösteren sarı halkalar.
    private func updateObjNode() {
        objNode?.removeFromParentNode()
        objNode = nil
        guard mode == .object, let c = objCenter else { return }
        let root = SCNNode()
        for dy: Float in [-0.3, 0, 0.3] {
            let ring = SCNTorus(ringRadius: CGFloat(objRadius), pipeRadius: 0.004)
            let mat = SCNMaterial()
            mat.diffuse.contents = UIColor.yellow
            mat.lightingModel = .constant
            ring.materials = [mat]
            let n = SCNNode(geometry: ring)
            n.position = SCNVector3(0, dy, 0)
            root.addChildNode(n)
        }
        root.position = SCNVector3(c.x, c.y, c.z)
        scnView.scene.rootNode.addChildNode(root)
        objNode = root
    }

    func teardown() {
        stopTimer()
        scnView.session.pause()
        scnView.session.delegate = nil
        scnView.delegate = nil
        objNode?.removeFromParentNode(); objNode = nil
        anchors.removeAll(); keyframes.removeAll()
        nodeLock.lock(); nodes.removeAll(); nodeLock.unlock()
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.elapsed += 1 }
    }
    private func stopTimer() { timer?.invalidate(); timer = nil }

    // MARK: Birleştirme
    static func merge(_ list: [ARMeshAnchor]) -> MergedMesh {
        var out = MergedMesh()
        for a in list {
            let g = a.geometry
            let n = g.vertices.count
            let base = UInt32(out.vertices.count)
            let c0 = a.transform.columns.0, c1 = a.transform.columns.1, c2 = a.transform.columns.2
            let rot = simd_float3x3(SIMD3<Float>(c0.x, c0.y, c0.z), SIMD3<Float>(c1.x, c1.y, c1.z), SIMD3<Float>(c2.x, c2.y, c2.z))
            var wn = [SIMD3<Float>](); wn.reserveCapacity(n)
            for i in 0..<n {
                let v = g.vertices.vec3(i)
                let w = a.transform * SIMD4<Float>(v.x, v.y, v.z, 1)
                out.vertices.append(SIMD3<Float>(w.x, w.y, w.z))
                out.colors.append(SIMD3<UInt8>(150, 150, 150))
                wn.append(rot * g.normals.vec3(i))
            }
            let fc = g.faces.count
            for i in 0..<fc {
                var t = g.faces.tri(i)
                let pa = out.vertices[Int(base + t.x)], pb = out.vertices[Int(base + t.y)], pc = out.vertices[Int(base + t.z)]
                let cr = simd_cross(pb - pa, pc - pa)
                let maxE = max(simd_length(pb - pa), max(simd_length(pc - pb), simd_length(pa - pc)))
                if maxE > 0.12 && 0.5 * simd_length(cr) < 0.03 * maxE * maxE { continue }   // ince uzun köprü üçgeni: dokuyu çizgi gibi çeker
                let avg = wn[Int(t.x)] + wn[Int(t.y)] + wn[Int(t.z)]
                if simd_dot(cr, avg) < 0 { let tmp = t.y; t.y = t.z; t.z = tmp }   // tutarlı sarım: yüzler tarayıcıya bakar
                out.triangles.append(SIMD3<UInt32>(base + t.x, base + t.y, base + t.z))
                out.faceClass.append(g.classification?.u8(i) ?? 0)
            }
        }
        return out
    }

    // MARK: ARSessionDelegate
    func session(_ session: ARSession, didAdd list: [ARAnchor]) { track(list) }
    func session(_ session: ARSession, didUpdate list: [ARAnchor]) { track(list) }
    func session(_ session: ARSession, didRemove list: [ARAnchor]) {
        nodeLock.lock()
        for a in list { anchors[a.identifier] = nil; nodes[a.identifier] = nil }
        nodeLock.unlock()
        recount()
    }

    func sessionWasInterrupted(_ session: ARSession) {
        if phase == .scanning { pause() }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard phase == .scanning else { return }
        let ct = frame.camera.transform.columns.3
        camPos = SIMD3<Float>(ct.x, ct.y, ct.z)
        refreshOverlay(frame.timestamp)

        // Hareket bulanıklığı kontrolü: (dönme + yanal hız) × pozlama süresi × odak uzaklığı ≈ görüntüdeki kayma (piksel).
        // Loş odada pozlama uzar, bu yüzden daha yavaş gezmek gerekir.
        var steady = frame.camera.trackingState == .normal
        var blurry = false
        if let p = prevTransform, frame.timestamp > prevTime {
            let dt = Float(frame.timestamp - prevTime)
            let t0 = p.columns.3, t1 = frame.camera.transform.columns.3
            let lin = simd_length(SIMD3<Float>(t1.x - t0.x, t1.y - t0.y, t1.z - t0.z)) / dt
            let q0 = simd_quatf(p), q1 = simd_quatf(frame.camera.transform)
            let ang = 2 * acos(min(1, abs(simd_dot(q0.vector, q1.vector)))) / dt
            let exposure = Float(max(frame.camera.exposureDuration, 1.0 / 120.0))
            let fx = frame.camera.intrinsics[0][0]
            let blurPx = (ang + lin / 1.5) * exposure * fx
            if blurPx > 4.0 { steady = false; blurry = true }
        }
        prevTransform = frame.camera.transform; prevTime = frame.timestamp
        let warn = liveWarning(frame, blurry: blurry)
        if let w = warn, w.1 { steady = false }
        let msg: String? = warn?.0
        if msg != holdMessage {
            holdMessage = msg
            if msg != nil && frame.timestamp - lastHaptic > 4 {
                lastHaptic = frame.timestamp
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
        }

        guard steady, !busy, keyframes.count < 160, frame.timestamp - lastCaptureTime > 0.25 else { return }
        let c2 = frame.camera.transform.columns.2
        let fwd = -SIMD3<Float>(c2.x, c2.y, c2.z)
        var sp = spacing
        var cosLimit: Float = 0.95
        if mode == .object {
            // Yalnızca nesneye bakan, yakın ve sık aralıklı kareler alınır
            guard let oc = objCenter else { return }
            let toC = oc - camPos
            let dist = simd_length(toC)
            if dist < 0.15 || dist > 2.0 || simd_dot(toC / dist, fwd) < 0.85 { return }
            sp = spacing * 0.4
            cosLimit = 0.97
        }
        for k in keyframes where simd_distance(k.pos, camPos) < sp && simd_dot(k.fwd, fwd) > cosLimit { return }
        busy = true
        lastCaptureTime = frame.timestamp
        work.async { [weak self] in
            guard let self else { return }
            let k = self.capture(frame)
            DispatchQueue.main.async {
                if let k = k { self.keyframes.append(k); self.keyframeCount = self.keyframes.count; self.noteCoverage(k.pos) }
                self.busy = false
            }
        }
    }

    /// Canlı uyarı: sorunu ve ne yapılacağını söyler. İkinci değer true ise kare alımı durur.
    private func liveWarning(_ frame: ARFrame, blurry: Bool) -> (String, Bool)? {
        switch frame.camera.trackingState {
        case .notAvailable:
            return ("Takip kaybedildi. Bekleyin, telefonu sabit tutun.", true)
        case .limited(let reason):
            switch reason {
            case .initializing: return ("Başlatılıyor… Bekleyin, telefonu yavaşça hareket ettirin.", true)
            case .relocalizing: return ("Konum aranıyor. Bekleyin ve daha önce taranan yere bakın.", true)
            case .excessiveMotion: return ("Çok hızlı hareket. Yavaşlayın.", true)
            case .insufficientFeatures: return ("Yüzey çok düz veya karanlık. Dokulu bir yere bakın, ışığı artırın.", true)
            @unknown default: return ("Takip zayıf. Bekleyin.", true)
            }
        case .normal:
            break
        }
        if blurry { return ("Telefonu yavaşlat: kare bulanık. Netleşmesi bekleniyor…", true) }
        let dark = frame.camera.exposureDuration > 0.04 || (frame.lightEstimate?.ambientIntensity ?? 1000) < 150
        if dark { return ("Işık yetersiz: ışığı artırın. Renk ve netlik bozulur.", false) }
        if (frame.lightEstimate?.ambientIntensity ?? 1000) > 2500 {
            return ("Çok parlak: pencereye veya lambaya doğrudan bakmayın.", false)
        }
        if mode == .object, let oc = objCenter {
            let d = simd_distance(camPos, oc)
            if d < 0.2 { return ("Nesneye çok yakın: biraz uzaklaşın, odak bozulur.", false) }
            if d > 1.5 { return ("Nesneden uzaksınız: yaklaşın.", false) }
        }
        return nil
    }

    /// Nesne modunda hangi yönlerden kare alındığını izler (12 dilim + üst).
    private func noteCoverage(_ p: SIMD3<Float>) {
        guard mode == .object, let c = objCenter else { return }
        let dx = p.x - c.x, dz = p.z - c.z, dy = p.y - c.y
        let h = hypot(dx, dz)
        let elev = atan2(dy, max(h, 0.01))
        if elev > 0.87 { objTop = true }                       // ≈ 50° üstten
        if elev < 1.2 {
            let az = atan2(dz, dx) + Float.pi
            objSectors.insert(min(11, Int(az / (2 * Float.pi) * 12)))
        }
        objSides = objSectors.count
    }

    private func track(_ list: [ARAnchor]) {
        for case let m as ARMeshAnchor in list { anchors[m.identifier] = m }
        recount()
    }

    private func recount() {
        triangleCount = anchors.values.reduce(0) { $0 + $1.geometry.faces.count }
    }

    // MARK: Canlı tel ağ (uzaklığa göre renkli)
    private func refreshOverlay(_ t: TimeInterval) {
        guard !overlayBusy, t - lastOverlayTime > 0.25 else { return }
        overlayBusy = true; lastOverlayTime = t
        let cp = camPos
        let list = anchors.values.filter {
            let p = $0.transform.columns.3
            return simd_distance(SIMD3<Float>(p.x, p.y, p.z), cp) < 7
        }
        overlayQ.async { [weak self] in
            guard let self else { return }
            var pairs: [(SCNNode, SCNGeometry)] = []
            for a in list {
                self.nodeLock.lock(); let n = self.nodes[a.identifier]; self.nodeLock.unlock()
                if let n = n { pairs.append((n, MeshBuilder.overlay(a, cam: cp))) }
            }
            DispatchQueue.main.async {
                for (n, g) in pairs { n.geometry = g }
                self.overlayBusy = false
            }
        }
    }

    func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let m = anchor as? ARMeshAnchor else { return nil }
        let node = SCNNode(geometry: MeshBuilder.overlay(m, cam: camPos))
        nodeLock.lock(); nodes[m.identifier] = node; nodeLock.unlock()
        return node
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let m = anchor as? ARMeshAnchor else { return }
        node.geometry = MeshBuilder.overlay(m, cam: camPos)
    }

    // MARK: Net kare yakalama (doku için)
    private func capture(_ frame: ARFrame) -> KeyFrame? {
        let pb = frame.capturedImage
        let w = CVPixelBufferGetWidth(pb)
        let ci = CIImage(cvPixelBuffer: pb)
        let sc = 1024 / CGFloat(w)
        let small = ci.transformed(by: CGAffineTransform(scaleX: sc, y: sc))
        guard let cg = Self.ciContext.createCGImage(small, from: small.extent),
              let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.7) else { return nil }

        var depth: [Float] = []; var dw = 0, dh = 0
        if let dm = frame.smoothedSceneDepth?.depthMap ?? frame.sceneDepth?.depthMap {
            CVPixelBufferLockBaseAddress(dm, .readOnly)
            if let base = CVPixelBufferGetBaseAddress(dm) {
                dw = CVPixelBufferGetWidth(dm); dh = CVPixelBufferGetHeight(dm)
                let bpr = CVPixelBufferGetBytesPerRow(dm)
                depth = [Float](repeating: 0, count: dw * dh)
                for yy in 0..<dh {
                    let row = base.advanced(by: yy * bpr).assumingMemoryBound(to: Float32.self)
                    for xx in 0..<dw {
                        let z = row[xx]
                        depth[yy * dw + xx] = z.isFinite && z > 0 ? z : 0
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(dm, .readOnly)
        }
        let K = frame.camera.intrinsics
        let t = frame.camera.transform
        let c3 = t.columns.3, c2 = t.columns.2
        return KeyFrame(jpeg: jpeg, view: simd_inverse(t),
                        pos: SIMD3<Float>(c3.x, c3.y, c3.z), fwd: -SIMD3<Float>(c2.x, c2.y, c2.z),
                        fx: K[0][0], fy: K[1][1], cx: K[2][0], cy: K[2][1],
                        w: Float(frame.camera.imageResolution.width), h: Float(frame.camera.imageResolution.height),
                        depth: depth, dw: dw, dh: dh)
    }
}
