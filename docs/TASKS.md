# Görevler

## Faz 1
- [x] TunlukCore: geometri, yerleşimler, kenar algılama + hysteresis, ortak sınır, restore, state machine
- [x] Tunluk: menü çubuğu, izin akışı, sürükleme algılama, önizleme, commit, restore, Esc iptali
- [x] Birim testleri yazıldı
- [x] Ayarlar penceresi (SwiftUI) yazıldı — görsel kontrol bekliyor
- [ ] Mac'te `swift test` geçti (Xcode gerekir)
- [x] Mac'te `.app` derlendi ve açıldı (2026-11-26)
- [x] Alt kenar: üçte bir / üçte iki (2026-11-26)
- [ ] Menüden "Alt kenar → üçte birler" seçeneği ayara kaydoluyor mu
- [ ] Manuel UX testleri (TEST_REPORT.md listesi)

## Sonraki
- [ ] Üst kenarda Mission Control tetiklenmesi çakışma testi
- [ ] Ekran kaydı ile tetik mesafesi ölçümü
- [ ] Undo (son yerleşimi geri al)
- [ ] Ayarlar penceresi

## Düzeltilecekler (2026-11-26, ilk gerçek kullanım sonrası)
- [ ] Önizleme fazla koyu/ağır (lacivert blok) → daha açık, cam efekti, ince vurgu kenarı
- [ ] Önizleme bırakınca ekranda kalıyor mu? (ekran görüntüsünde açık kalmış görünüyor) — kontrol + garanti gizleme
- [ ] Önizleme animasyonu akıcılığı (pencere çerçevesi animasyonu → katman animasyonu)
- [ ] Eski boyuta dönüş: sıçrama / imleç dışarıda kalma var mı
- [ ] Düzen paneli konumu/boyutu, açılma hassasiyeti
- [ ] Birlikte boyutlandırma: ortak kenarı tutma zorluğu
- [ ] Üst kenar: Mission Control ile çakışma
- [ ] Esc iptali (Giriş İzleme izni gerekebilir)
- [ ] İki monitör ortak sınırı (bekleme süresi)
- [ ] İmza sertifikası kuruldu mu, izin derlemeler arasında kalıyor mu
