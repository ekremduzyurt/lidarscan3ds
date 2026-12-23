import SwiftUI
import SceneKit
import ARKit
import Photos

let accent = Color(red: 0.30, green: 0.52, blue: 0.42)

let brand = Color(red: 0.11, green: 0.35, blue: 0.65)
let brandDark = Color(red: 0.04, green: 0.15, blue: 0.27)
let brandTeal = Color(red: 0.05, green: 0.55, blue: 0.62)
let pageBG = Color(red: 0.94, green: 0.96, blue: 0.99)

struct SplashView: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.white, Color(red: 0.88, green: 0.93, blue: 0.99)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 28)
                        .fill(LinearGradient(colors: [brandDark, brand], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 120, height: 120)
                        .shadow(color: brand.opacity(0.35), radius: 14, y: 6)
                    Image(systemName: "cube.transparent").font(.system(size: 58, weight: .regular)).foregroundStyle(.white)
                }
                Text("LiDAR Scan").font(.system(size: 32, weight: .bold)).foregroundStyle(brandDark)
                Text("Product by Ekrem DÜZYURT").font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
            }
        }
    }
}

struct MenuRow<Dest: View>: View {
    let title: String
    let icon: String
    let tint: Color
    let dest: Dest

    var body: some View {
        NavigationLink(destination: dest) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 36, height: 36).background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                Text(title).font(.body).foregroundStyle(brandDark)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(white: 0.7))
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct HomeView: View {
    @State private var scanMode: ScanMode?
    @State private var noLidar = false

    private func startScan(_ m: ScanMode) {
        if ScannerModel.isSupported { scanMode = m } else { noLidar = true }
    }

    private func scanCard(title: String, note: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon).font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 52, height: 52).background(tint, in: RoundedRectangle(cornerRadius: 14))
                Text(title).font(.headline).foregroundStyle(brandDark)
                Text(note).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: Color.black.opacity(0.06), radius: 10, y: 3)
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("LiDAR Scan").font(.system(size: 32, weight: .bold)).foregroundStyle(brandDark)
                        Text("Mahal ve nesne 3D tarama").font(.subheadline).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top, spacing: 14) {
                        scanCard(title: "Mahal Tarama", note: "Oda ölçüsü, alan ve kat planı", icon: "viewfinder", tint: brand) { startScan(.room) }
                        scanCard(title: "Nesne Tarama", note: "Masa üstü ve tekil nesneler", icon: "cube.transparent", tint: brandTeal) { startScan(.object) }
                    }
                    VStack(spacing: 0) {
                        MenuRow(title: "Kayıtlı Taramalar", icon: "cube", tint: brand, dest: ScanListView())
                        Divider().padding(.leading, 64)
                        MenuRow(title: "Kayıtlı Görseller", icon: "photo.on.rectangle", tint: brandTeal, dest: ImagesView())
                        Divider().padding(.leading, 64)
                        MenuRow(title: "Ölçüm Aracı", icon: "ruler", tint: Color(red: 0.85, green: 0.45, blue: 0.10), dest: MeasureHome())
                    }
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                    .shadow(color: Color.black.opacity(0.05), radius: 8, y: 2)
                    VStack(spacing: 0) {
                        MenuRow(title: "Depolama Yönetimi", icon: "internaldrive", tint: Color(white: 0.4), dest: StorageView())
                        Divider().padding(.leading, 64)
                        MenuRow(title: "Ayarlar", icon: "gearshape", tint: Color(white: 0.4), dest: SettingsView())
                        Divider().padding(.leading, 64)
                        MenuRow(title: "Nasıl Kullanılır", icon: "questionmark.circle", tint: brand, dest: HelpView())
                    }
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                    .shadow(color: Color.black.opacity(0.05), radius: 8, y: 2)
                    Text("Product by Ekrem DÜZYURT").font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.top, 4)
                }
                .padding(20)
            }
            .background(pageBG.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .alert("Bu cihazda LiDAR yok.", isPresented: $noLidar) { Button("Tamam", role: .cancel) {} }
            .fullScreenCover(item: $scanMode) { ScanFlowView(mode: $0) }
        }
    }
}

struct ARContainer: UIViewRepresentable {
    let view: ARSCNView
    func makeUIView(context: Context) -> ARSCNView { view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

struct ScanFlowView: View {
    let mode: ScanMode
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ScannerModel
    @State private var askCancel = false
    @State private var showTips = false
    @State private var askFinish = false

    private var tips: String {
        mode == .room
        ? "• Işıkları açın; loş ortamda renk ve netlik bozulur.\n• Telefonu yavaş gezdirin. Uyarı çıkarsa bekleyin.\n• Zemin, tavan ve tüm duvarları tarayın.\n• Cam, ayna ve parlak yüzeylerde ölçü sapabilir."
        : "• İyi ışık kullanın.\n• Nesne düz renkli, temiz ve desensiz bir masada olsun; masadaki diğer eşyaları kaldırın.\n• 10 cm'den küçük nesnelerde ölçü ve yüzey hatalı olabilir.\n• Parlak, şeffaf veya siyah nesneler iyi taranmaz."
    }

    private func finishTapped() {
        if mode == .object && model.objSides < 6 { askFinish = true } else { model.finish() }
    }

    init(mode: ScanMode) {
        self.mode = mode
        _model = StateObject(wrappedValue: ScannerModel(mode: mode))
    }

    private var hint: String {
        if mode == .room { return "Çizgi rengi uzaklığı gösterir: kırmızı yakın, yeşil uzak. Duvar, zemin ve tavanı yavaşça gez." }
        if model.objCenter == nil { return "Nesneyi ekranın ortasına alın, 0,3–1 m yaklaşın ve 'Nesneyi Seç'e dokunun." }
        return "Sarı halkanın içindekiler alınır. Nesnenin etrafında yavaşça dönün; yanlarını ve üstünü tarayın."
    }

    private var canFinish: Bool {
        let minimumTriangles = mode == .object ? 80 : 500
        return model.triangleCount >= minimumTriangles && (mode != .object || model.objCenter != nil)
    }

    private var objectPanel: some View {
        VStack(spacing: 8) {
            if model.objCenter != nil {
                HStack {
                    Text("Çap: \(Int(model.objRadius * 200)) cm").font(.footnote.monospacedDigit())
                    Slider(value: Binding(get: { Double(model.objRadius) }, set: { model.setRadius(Float($0)) }), in: 0.10...0.80)
                }
                Text("Yönler \(model.objSides)/12 · Üst \(model.objTop ? "✓" : "—")").font(.footnote.monospacedDigit())
                Button("Yeniden Seç") { model.pickObject() }.buttonStyle(.bordered)
            } else {
                Button { model.pickObject() } label: {
                    Label("Nesneyi Seç", systemImage: "scope").font(.headline)
                        .padding(.horizontal, 22).padding(.vertical, 12)
                        .background(Color.yellow, in: Capsule()).foregroundStyle(.black)
                }
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    var body: some View {
        ZStack {
            if let r = model.result {
                NavigationStack {
                    ResultView(data: r, onClose: { model.teardown(); ScanStore.clearTemp(); dismiss() })
                }
            } else {
                scanBody
            }
        }
        .onAppear { if model.phase == .ready { showTips = true } }
        .onDisappear { model.teardown(); UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: model.phase) { p in UIApplication.shared.isIdleTimerDisabled = (p == .scanning || p == .analyzing) }
        .alert("Tarama öncesi", isPresented: $showTips) {
            Button("Başla") { model.start() }
        } message: { Text(tips) }
    }

    private var scanBody: some View {
        ZStack {
            ARContainer(view: model.scnView).ignoresSafeArea()
            if mode == .object && model.objCenter == nil && model.phase == .scanning {
                Image(systemName: "plus").font(.system(size: 44, weight: .thin)).foregroundStyle(.yellow)
            }
            VStack {
                HStack {
                    Button { askCancel = true } label: {
                        Image(systemName: "xmark").font(.headline).padding(12)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    Spacer()
                    Text("\(model.triangleCount) üçgen · \(model.keyframeCount) kare · \(model.elapsed / 60):\(String(format: "%02d", model.elapsed % 60))")
                        .font(.footnote.monospacedDigit()).padding(8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                if model.phase == .scanning {
                    Text(model.holdMessage ?? hint)
                        .font(.footnote).multilineTextAlignment(.center).padding(8)
                        .background(model.holdMessage == nil ? AnyShapeStyle(Material.ultraThinMaterial) : AnyShapeStyle(Color.orange.opacity(0.85)), in: Capsule())
                }
                if let e = model.errorMessage { Text(e).font(.footnote).foregroundStyle(.red).padding(6).background(.ultraThinMaterial, in: Capsule()) }
                Spacer()
                if mode == .object && model.phase != .analyzing { objectPanel }
                HStack(spacing: 30) {
                    Button {
                        model.phase == .scanning ? model.pause() : model.resume()
                    } label: {
                        Image(systemName: model.phase == .scanning ? "pause.fill" : "play.fill")
                            .font(.title2).frame(width: 64, height: 64).background(.ultraThinMaterial, in: Circle())
                    }
                    Button { finishTapped() } label: {
                        Label("Bitir", systemImage: "checkmark").font(.headline)
                            .padding(.horizontal, 26).padding(.vertical, 18)
                            .background(accent, in: Capsule()).foregroundStyle(.white)
                    }
                    .disabled(!canFinish)
                    .opacity(canFinish ? 1 : 0.5)
                }
                .padding(.bottom, 10)
            }
            .padding()
            if model.phase == .analyzing {
                ZStack {
                    Color.black.opacity(0.6).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView().tint(.white).scaleEffect(1.4)
                        Text(mode == .object ? "Nesne ayıklanıyor, renkler hesaplanıyor…" : "Renkler ve ölçüler hesaplanıyor…").foregroundStyle(.white)
                    }
                }
            }
        }
        .alert("Tarama iptal edilsin mi?", isPresented: $askCancel) {
            Button("İptal Et ve Sil", role: .destructive) { model.teardown(); ScanStore.clearTemp(); dismiss() }
            Button("Devam Et", role: .cancel) {}
        } message: { Text("Kaydedilmemiş tarama hiçbir yere yazılmaz ve silinir.") }
        .alert("Nesne yeterince dolaşılmadı", isPresented: $askFinish) {
            Button("Yine de Bitir") { model.finish() }
            Button("Devam Et", role: .cancel) {}
        } message: { Text("Yalnızca \(model.objSides)/12 yön tarandı. Eksik yüzeyler boş kalabilir.") }
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct ShareItem: Identifiable { let id = UUID(); let url: URL }

struct PreviewView: UIViewRepresentable {
    let scene: SCNScene
    @Binding var viewRef: SCNView?
    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.scene = scene
        v.allowsCameraControl = true
        v.pointOfView = scene.rootNode.childNode(withName: "cam", recursively: false)
        v.backgroundColor = .black
        DispatchQueue.main.async { viewRef = v }
        return v
    }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}

struct PreviewScreen: View {
    let mesh: MergedMesh
    let tex: TexSource?
    @Environment(\.dismiss) private var dismiss
    @State private var scene: SCNScene?
    @State private var ref: SCNView?
    @State private var cull = 0
    @State private var message: String?

    private var cullTitle: String { ["Tek yüz", "Çift yüz", "Ters yüz"][cull] }

    var body: some View {
        ZStack(alignment: .top) {
            if let s = scene { PreviewView(scene: s, viewRef: $ref).ignoresSafeArea() }
            else { ProgressView().tint(.white) }
            VStack(alignment: .leading) {
                HStack {
                    Button("Galeriye Kaydet") { saveToGallery() }.buttonStyle(.bordered).tint(.white)
                    Button(cullTitle) {
                        cull = (cull + 1) % 3
                        if let s = scene { MeshBuilder.setCull(s, mode: cull) }
                    }.buttonStyle(.bordered).tint(.white)
                    Spacer()
                    Button("Kapat") { dismiss() }.buttonStyle(.borderedProminent)
                }
                if let m = message { Text(m).font(.footnote).foregroundStyle(.white).padding(8).background(Color.black.opacity(0.6), in: Capsule()) }
            }.padding()
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            guard scene == nil else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let s = MeshBuilder.previewScene(mesh, tex)
                DispatchQueue.main.async { scene = s }
            }
        }
    }

    private func saveToGallery() {
        guard let img = ref?.snapshot() else { message = "Görüntü alınamadı."; return }
        ScanStore.shared.saveImage(img)
        PHPhotoLibrary.shared().performChanges({
            _ = PHAssetChangeRequest.creationRequestForAsset(from: img)
        }) { ok, _ in
            DispatchQueue.main.async { message = ok ? "Galeriye kaydedildi." : "Fotoğraflar'a kaydedilemedi. İzni Ayarlar'dan kontrol edin." }
        }
    }
}
