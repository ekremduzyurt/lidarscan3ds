import SwiftUI

struct ResultView: View {
    @State private var data: ScanData
    let onClose: () -> Void
    @ObservedObject private var store = ScanStore.shared
    @State private var share: ShareItem?
    @State private var showPreview = false
    @State private var showPlan = false
    @State private var busy = false
    @State private var msg: String?
    @State private var askClose = false
    @State private var autoOpened = false

    init(data: ScanData, onClose: @escaping () -> Void) {
        _data = State(initialValue: data)
        self.onClose = onClose
    }

    private var a: Analysis { data.analysis }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        TextField(a.isObject ? "Nesne adı" : "Oda adı", text: $data.name)
                            .font(.system(size: 34, design: .serif)).submitLabel(.done)
                        Spacer()
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 34)).foregroundStyle(accent)
                    }
                    Text(a.summary).font(.title3.bold())
                    Text(a.isObject
                         ? "Boy × en × yükseklik · Taban alanı \(Units.smallArea(a.area))"
                         : "\(a.walls.count) duvar · \(a.windows.count) pencere · \(a.doors.count) kapı · \(a.objects.count) nesne · Yükseklik \(Units.len(a.height))")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let c = a.texCoverage {
                        Text("Doku kapsaması: %\(Int(c * 100))").font(.footnote).foregroundStyle(c < 0.6 ? Color.orange : Color.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)], alignment: .leading, spacing: 8) {
                        chip("3D model") { showPreview = true }
                        chip(a.isObject ? "Üstten plan" : "Kat planı") { showPlan = true }
                        chip("USDZ") { export(.usdz) }
                        chip("PDF") { export(.pdf) }
                        chip("DXF") { export(.dxf) }
                        Menu {
                            Button("PLY (renkli)") { export(.ply) }
                            Button("OBJ (renkli)") { export(.obj) }
                            Button("STL (renksiz)") { export(.stl) }
                        } label: { chipLabel("Diğer ▾") }
                    }
                }
                .padding(18)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))

                if let w = a.warnings, !w.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Dikkat", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.orange)
                        ForEach(w, id: \.self) { Text("• " + $0).font(.subheadline) }
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                }

                Button { showPreview = true } label: {
                    Label("3D Modeli Gör", systemImage: "cube").frame(maxWidth: .infinity).padding(.vertical, 6)
                }.buttonStyle(.bordered).tint(accent)

                if busy { HStack { ProgressView(); Text("Hazırlanıyor…").foregroundStyle(.secondary) } }
                if let m = msg { Text(m).font(.footnote).foregroundStyle(.secondary) }

                Button { save() } label: {
                    Label(data.id == nil ? "Kaydet" : "Değişiklikleri Kaydet", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }.buttonStyle(.borderedProminent).tint(accent).disabled(busy)

                Button(role: .destructive) { if data.id == nil { askClose = true } else { onClose() } } label: {
                    Text(data.id == nil ? "Kaydetmeden Kapat" : "Kapat").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
            }
            .padding()
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard data.id == nil, !autoOpened else { return }
            autoOpened = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showPreview = true }
        }
        .sheet(item: $share) { ActivityView(items: [$0.url]) }
        .fullScreenCover(isPresented: $showPreview) { PreviewScreen(mesh: data.mesh, tex: data.tex) }
        .sheet(isPresented: $showPlan) { NavigationStack { MeasureView(name: data.name, analysis: data.analysis) } }
        .confirmationDialog("Kaydedilmemiş tarama silinsin mi?", isPresented: $askClose, titleVisibility: .visible) {
            Button("Sil ve Çık", role: .destructive) { onClose() }
            Button("Vazgeç", role: .cancel) {}
        }
    }

    private func chipLabel(_ t: String) -> some View {
        Text(t).font(.subheadline).foregroundStyle(accent)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(accent.opacity(0.12), in: Capsule())
            .overlay(Capsule().stroke(accent.opacity(0.5), lineWidth: 1))
    }
    private func chip(_ t: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { chipLabel(t) }
    }

    private func save() {
        busy = true; msg = nil
        let d = data
        DispatchQueue.global(qos: .userInitiated).async {
            let thumb = d.id == nil ? MeshBuilder.thumbnail(d.mesh, d.tex) : nil
            let plan = d.id == nil ? PlanRenderer.image(d.analysis) : nil
            do {
                let id = try ScanStore.shared.save(d, thumb: thumb, plan: plan)
                DispatchQueue.main.async { data.id = id; busy = false; msg = d.analysis.isObject ? "Kaydedildi. Üstten plan Kayıtlı Görseller'e eklendi." : "Kaydedildi. Kat planı Kayıtlı Görseller'e eklendi." }
            } catch {
                DispatchQueue.main.async { busy = false; msg = "KAYDEDİLEMEDİ: \(error.localizedDescription)" }
            }
        }
    }

    private func export(_ k: ExportKind) {
        busy = true; msg = nil
        let d = data
        let job = {
            do {
                let u = try Exporter.make(k, d)
                DispatchQueue.main.async { busy = false; share = ShareItem(url: u) }
            } catch {
                DispatchQueue.main.async { busy = false; msg = error.localizedDescription }
            }
        }
        if k == .usdz { DispatchQueue.main.async(execute: job) } else { DispatchQueue.global(qos: .userInitiated).async(execute: job) }
    }
}

struct ScanListView: View {
    @ObservedObject private var store = ScanStore.shared
    var body: some View {
        List {
            if store.scans.isEmpty { Text("Henüz kayıtlı tarama yok.").foregroundStyle(.secondary) }
            ForEach(store.scans) { s in
                NavigationLink(destination: ScanDetailView(meta: s)) {
                    HStack(spacing: 12) {
                        if let img = UIImage(contentsOfFile: store.thumbURL(s.id).path) {
                            Image(uiImage: img).resizable().scaledToFill().frame(width: 64, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
                        } else { RoundedRectangle(cornerRadius: 8).fill(.gray.opacity(0.3)).frame(width: 64, height: 48) }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name).font(.headline)
                            Text("\(s.analysis.summary) · \(ScanStore.fmt(ScanStore.size(of: store.dir(s.id))))")
                                .font(.caption).foregroundStyle(.secondary)
                            Text((s.analysis.isObject ? "Nesne · " : "Mahal · ") + DateFormatter.localizedString(from: s.date, dateStyle: .medium, timeStyle: .short)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .swipeActions { Button(role: .destructive) { store.delete(s.id) } label: { Label("Sil", systemImage: "trash") } }
            }
        }
        .navigationTitle("Kayıtlı Taramalar")
    }
}

struct ScanDetailView: View {
    let meta: ScanMeta
    @Environment(\.dismiss) private var dismiss
    @State private var data: ScanData?
    @State private var failed = false
    var body: some View {
        Group {
            if let d = data { ResultView(data: d, onClose: { dismiss() }) }
            else if failed { Text("Tarama dosyası okunamadı.").foregroundStyle(.secondary) }
            else { ProgressView("Yükleniyor…") }
        }
        .onAppear {
            guard data == nil else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let m = ScanStore.shared.loadMesh(meta.id)
                let t = ScanStore.shared.loadTex(meta.id)
                DispatchQueue.main.async {
                    if let m = m { data = ScanData(id: meta.id, name: meta.name, date: meta.date, mesh: m, analysis: meta.analysis, tex: t) }
                    else { failed = true }
                }
            }
        }
    }
}

struct ImagesView: View {
    @ObservedObject private var store = ScanStore.shared
    var body: some View {
        ScrollView {
            if store.images.isEmpty { Text("Henüz kayıtlı görsel yok.").foregroundStyle(.secondary).padding() }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6)], spacing: 6) {
                ForEach(store.images, id: \.self) { u in
                    NavigationLink(destination: ImageDetail(url: u)) {
                        if let img = UIImage(contentsOfFile: u.path) {
                            Image(uiImage: img).resizable().scaledToFill().frame(height: 110).clipped().background(Color.white)
                        }
                    }
                }
            }.padding(6)
        }
        .navigationTitle("Kayıtlı Görseller")
    }
}

struct ImageDetail: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack {
            if let img = UIImage(contentsOfFile: url.path) { Image(uiImage: img).resizable().scaledToFit() }
            Text(ScanStore.fmt(ScanStore.size(of: url))).font(.caption).foregroundStyle(.secondary)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) { ShareLink(item: url) }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(role: .destructive) { ScanStore.shared.deleteImage(url); dismiss() } label: { Image(systemName: "trash") }
            }
        }
    }
}

struct MeasureHome: View {
    @ObservedObject private var store = ScanStore.shared
    var body: some View {
        List {
            if store.scans.isEmpty { Text("Ölçmek için önce bir tarama kaydedin.").foregroundStyle(.secondary) }
            ForEach(store.scans) { s in
                NavigationLink(destination: MeasureView(name: s.name, analysis: s.analysis)) {
                    VStack(alignment: .leading) {
                        Text(s.name).font(.headline)
                        Text(s.analysis.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Ölçüm Aracı")
    }
}

struct MeasureView: View {
    let name: String
    let analysis: Analysis
    private let image: UIImage
    @State private var p1: (Float, Float)?
    @State private var p2: (Float, Float)?
    @Environment(\.dismiss) private var dismiss

    init(name: String, analysis: Analysis) {
        self.name = name; self.analysis = analysis
        image = PlanRenderer.image(analysis)
    }

    private var dist: Float? {
        guard let a = p1, let b = p2 else { return nil }
        return hypot(a.0 - b.0, a.1 - b.1)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                GeometryReader { geo in
                    let w = geo.size.width
                    let tf = PlanXform(analysis, size: CGSize(width: 1000, height: 1000), margin: 90)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image).resizable().frame(width: w, height: w)
                        Canvas { ctx, _ in
                            func pt(_ p: (Float, Float)) -> CGPoint {
                                let q = tf.pt(p.0, p.1); return CGPoint(x: q.x * w / 1000, y: q.y * w / 1000)
                            }
                            if let a = p1, let b = p2 {
                                var path = Path(); path.move(to: pt(a)); path.addLine(to: pt(b))
                                ctx.stroke(path, with: .color(.red), lineWidth: 3)
                            }
                            for p in [p1, p2] {
                                if let p = p {
                                    let c = pt(p)
                                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), with: .color(.red))
                                }
                            }
                        }.allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                        let img = CGPoint(x: v.location.x * 1000 / w, y: v.location.y * 1000 / w)
                        let q = tf.inv(img)
                        if p1 == nil || p2 != nil { p1 = q; p2 = nil } else { p2 = q }
                    })
                }
                .aspectRatio(1, contentMode: .fit)
                .background(Color.white)

                HStack {
                    Text(dist.map { "Mesafe: \(Units.len($0))" } ?? "Plan üzerinde iki noktaya dokunun")
                        .font(.headline)
                    Spacer()
                    if p1 != nil { Button("Temizle") { p1 = nil; p2 = nil }.buttonStyle(.bordered) }
                }

                Text("Ölçüler").font(.title3.bold())
                ForEach(Array(Exporter.lines(ScanData(id: nil, name: name, date: Date(), mesh: MergedMesh(), analysis: analysis)).enumerated()), id: \.offset) { _, l in
                    Text(l).font(.subheadline)
                }
                Text("Duvar toplamı: \(Units.len(analysis.perimeter)) · Yükseklik: \(Units.len(analysis.height))")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding()
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { ShareLink(item: Image(uiImage: image), preview: SharePreview(name, image: Image(uiImage: image))) } }
    }
}

struct StorageView: View {
    @ObservedObject private var store = ScanStore.shared
    @State private var tick = 0
    @State private var confirmScans = false
    @State private var confirmImages = false

    var body: some View {
        let _ = tick
        List {
            Section("Kullanılan alan") {
                row("Kayıtlı taramalar (\(store.scans.count))", ScanStore.size(of: store.scansDir))
                row("Kayıtlı görseller (\(store.images.count))", ScanStore.size(of: store.imagesDir))
                row("Geçici dosyalar", ScanStore.size(of: ScanStore.tmpDir))
            }
            Section {
                Button("Geçici dosyaları temizle") { ScanStore.clearTemp(); tick += 1 }
                Button("Tüm görselleri sil", role: .destructive) { confirmImages = true }
                Button("Tüm taramaları sil", role: .destructive) { confirmScans = true }
            } footer: {
                Text("Kaydetmediğiniz taramalar diske yazılmaz. Dışa aktarılan geçici dosyalar uygulama açılışında otomatik silinir.")
            }
        }
        .navigationTitle("Depolama")
        .confirmationDialog("Tüm taramalar silinsin mi?", isPresented: $confirmScans, titleVisibility: .visible) {
            Button("Sil", role: .destructive) { store.deleteAllScans(); tick += 1 }
        }
        .confirmationDialog("Tüm görseller silinsin mi?", isPresented: $confirmImages, titleVisibility: .visible) {
            Button("Sil", role: .destructive) { store.deleteAllImages(); tick += 1 }
        }
    }
    private func row(_ t: String, _ b: Int64) -> some View {
        HStack { Text(t); Spacer(); Text(ScanStore.fmt(b)).foregroundStyle(.secondary) }
    }
}

struct SettingsView: View {
    @AppStorage("unit") private var unit = "m"
    @AppStorage("exportUnit") private var exportUnit = "mm"
    @AppStorage("colorQuality") private var quality = 1
    var body: some View {
        Form {
            Section("Gösterim birimi") {
                Picker("Birim", selection: $unit) {
                    Text("m").tag("m"); Text("cm").tag("cm"); Text("mm").tag("mm")
                }.pickerStyle(.segmented)
            }
            Section("Dosya birimi (PLY/OBJ/STL/DXF)") {
                Picker("Birim", selection: $exportUnit) {
                    Text("m").tag("m"); Text("cm").tag("cm"); Text("mm").tag("mm")
                }.pickerStyle(.segmented)
            }
            Section {
                Picker("Renk kalitesi", selection: $quality) {
                    Text("Hızlı").tag(0); Text("Dengeli").tag(1); Text("Detaylı").tag(2)
                }.pickerStyle(.segmented)
            } header: { Text("Tarama") } footer: {
                Text("Detaylı: renk örneklemesi daha sık yapılır, daha iyi renk verir; pil ve ısınma artar.")
            }
        }
        .navigationTitle("Ayarlar")
    }
}

struct HelpView: View {
    var body: some View {
        List {
            Section("Mahal Tarama") {
                Text("1. Mahal Tarama'ya dokunun ve telefonu yavaşça gezdirin.")
                Text("2. Renkli tel ağ taranan yeri gösterir (kırmızı yakın, yeşil ve beyaz uzak). Duvar, zemin, tavan ve köşeleri mutlaka tarayın.")
                Text("3. Turuncu uyarı çıkarsa telefonu yavaşlatın; netleşene kadar renk alınmaz, tarama devam eder.")
                Text("4. Bitince 'Bitir'e dokunun. Oda ölçüleri ve renkli 3D model hesaplanır.")
            }
            Section("Nesne Tarama") {
                Text("1. Nesne Tarama'ya dokunun, nesneyi ekranın ortasına alın ve 'Nesneyi Seç'e dokunun.")
                Text("2. Sarı halkaları kaydırıcıyla nesneden biraz büyük olacak şekilde ayarlayın. Halkanın dışı ve masa yüzeyi alınmaz.")
                Text("3. Nesnenin etrafında yavaşça dönün; yanlarını ve üstünü tarayın. İyi ışık ve düz renkli bir masa daha temiz sonuç verir.")
                Text("4. 'Bitir'e dokunun. Yalnızca nesne ayıklanır; boy, en, yükseklik hesaplanır ve Kaydet ile saklanır.")
            }
            Section("Uyarılar") {
                Text("Işık yetersiz: ışığı artırın. Renk ve netlik bozulur.")
                Text("Hızlı hareket / bulanık kare: yavaşlayın, uyarı kalkana kadar bekleyin.")
                Text("Takip kaybı: telefonu sabit tutup bekleyin, dokulu bir yüzeye bakın.")
                Text("Nesneye çok yakın: biraz uzaklaşın (odak bozulur). Çok uzak: yaklaşın.")
                Text("Uyarı çıkınca telefon titrer. Bitişte 'Dikkat' kutusu eksikleri listeler.")
            }
            Section("Sonuç") {
                Text("Tarama bitince 3D model kendiliğinden açılır; Kapat ile sonuç ekranına dönersiniz.")
                Text("Kaydet ile tarama saklanır. Kaydetmezseniz hiçbir şey diske yazılmaz.")
                Text("USDZ, PDF, DXF, PLY, OBJ, STL dosyaları paylaşılabilir. Renk PLY ve OBJ'de korunur.")
                Text("Ölçüm Aracı: kat planında iki noktaya dokunarak mesafe ölçün.")
            }
            Section("Not") {
                Text("Ölçüler LiDAR ağından tahmin edilir; cam, ayna ve parlak yüzeylerde sapma olabilir. Duvar, pencere, kapı ve nesne sayıları ARKit sınıflandırmasına dayanır.")
                    .font(.footnote)
            }
        }
        .navigationTitle("Nasıl Kullanılır")
    }
}
