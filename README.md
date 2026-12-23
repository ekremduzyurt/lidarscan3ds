# LiDARScan3D v6 - Mac'siz kurulum

1. github.com'da repo aç, bu klasörün İÇERİĞİNİ (Sources, ThirdParty, .github, project.yml, README.md) yükle.
   PC'de: git init && git add . && git commit -m init && git branch -M main
   git remote add origin <repo-url> && git push -u origin main
2. Actions > "Build IPA" bitince Artifacts'tan LiDARScan3D-ipa indir, zip'ten .ipa çıkar.
3. Sideloadly ile iPhone'a yükle. Ayarlar > Genel > VPN ve Cihaz Yönetimi > güven.

Menü: Mahal Tarama, Nesne Tarama, Kayıtlı Taramalar, Kayıtlı Görseller, Ölçüm Aracı, Depolama Yönetimi, Ayarlar, Nasıl Kullanılır.

Mahal Tarama: oda ölçüleri, alan (m²), kat planı, renkli 3D model.
Nesne Tarama: nesneyi ekranın ortasına alıp "Nesneyi Seç"e dokun, sarı halkaları nesneye göre ayarla, etrafında dön. Yalnızca nesne alınır (masa ve çevre atılır). Boy/en/yükseklik hesaplanır, kaydedilir.

Çıktı: USDZ, PDF, DXF, PLY/OBJ (renkli), STL. Kaydetmediğin tarama diske yazılmaz.
Product by Ekrem DÜZYURT

## TSDF ve Poisson tarama hattı

Tarama bitirilince seçilmiş ARKit depth kareleri dünya koordinatlarına geri taşınır ve seyrek TSDF voxel hacminde birleştirilir. Yeterli geçerli yüzey örneği varsa bu örneklerin normalleri vendored PoissonRecon C++ çözücüsüne verilir. Çıkan mesh kalite ve sınır kontrollerinden geçerse kullanılır; derinlik veya Poisson sonucu yetersizse mevcut ARKit mesh'i korunur. Nesne modunda birleştirme, nesne crop işleminden sonra yapılır.

PoissonRecon kaynakları ve lisansı `ThirdParty/PoissonRecon` altında bulunur. Swift ile native C++ arasındaki küçük köprü `Sources/PoissonBridge.mm` dosyasındadır; XcodeGen ayarları bridging header ve C++17'yi etkinleştirir.

Bu değişiklik için GitHub Actions'ta IPA derlemesi ayrıca çalıştırılmalıdır. Yerel ortamda Xcode/iOS SDK bulunmadığından burada IPA derlemesi yapılmadı.
