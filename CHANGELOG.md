# Changelog

## 0.7.10 — Çince ve güvenli kaldırma

- Basitleştirilmiş Çince dil desteği: kurulum, Ayarlar, menü çubuğu ve pencere değiştirici (Ayarlar → Genel → Dil). Çince çeviri: AeroCrafter.
- Pencere köşe yuvarlaklığı ayarı kararlı sürümden kaldırıldı (deneysel; yalnız betada). Daha önce ayarlanmış yuvarlaklık macOS Sistemi → Hepsini sıfırla ile ya da kaldırırken geri alınır.
- Yapan adı her yerde "AliK" olarak güncellendi (Hakkında, README, uygulama bilgisi).
- Kaldırırken Tunluk'un değiştirdiği macOS ayarları doğru geri yüklenir; kullanıcının sonradan yaptığı ayarlara dokunulmaz, geri yüklenemeyen ayar için Terminal komutu gösterilir.

## 0.7.9 — Kurulum ve açık görünüm

- Ayarlar sistemin açık/koyu görünümünü izliyor. Kurulum varsayılan koyu; sağ üstteki güneş/ay düğmesiyle açık yapılabilir. Kurulum ekranlarında her şey köşe çizgilerinin içinde. README görselleri GitHub açık temasına da uyuyor.
- Kurulumda "Tercihlerini belirle" adımına Orta tuşla kaydırma anahtarı eklendi (varsayılan kapalı); altında nerede çalıştığını, oyun/tasarım/3B uygulamalarında kendiliğinden kapalı olduğunu ve Ayarlar'dan nasıl kapatılacağını anlatan kısa not var.

## 0.7.8 — Yeni Ayarlar ve menü

- Menü çubuğu menüsü yeniden yapıldı: logolu durum başlığı ve açma/kapama anahtarı (menü kapanmadan canlı güncellenir), öndeki uygulamanın penceresini yarım/köşe/tam ekran/ortaya yerleştiren "Yerleştir" alt menüsü, uygulama bazında "için kapat", süreli "Duraklat" (1 saat / yarına kadar; uyandırmada ve açılışta da kontrol edilir) ve "Şimdi devam et". Menüden "Tunluk Hakkında" kaldırıldı (Ayarlar'da var). Duraklatılmış ya da izin eksikken menü çubuğu simgesinde küçük nokta görünür.
- Ayarlar penceresi yeniden tasarlandı: gruplu kartlar, her ayarın altında kendi açıklaması, yerleştirme sayfası bölümlere ayrıldı. Orta tuşla kaydırma kendi sayfasına taşındı; "Sürükleyerek yerleştirme" ana anahtarı Yerleştirme sayfasında. Pencere Değiştirici'de boyut için etiketli seçici ve "İzinler" kartı, "Görünüm" sayfası "macOS Sistemi" oldu, Kaldır düğmesi "Tehlikeli bölge" kartında.
- Pencere Değiştirici boyut önizlemesi minik bir panel; macOS Sistemi sayfasında döşeme boşluğu ve köşe yuvarlaklığı için animasyonlu önizlemeler. Tunluk'un pencere boşluğu ile macOS döşeme boşluğu açıklamaları netleşti. Yapan: AliK

## 0.7.7 — Akıcı geçişler

- Orta tuşla kaydırma artık varsayılan olarak her uygulamada, işaretçi kaydırılabilir içerikteyken çalışır. Oyunlar, tasarım/3B/video uygulamaları, tam ekran pencereler ve düğme/araç çubuğu üzerindeki tıklamalar otomatik atlanır. Ayarlar'da "Her zaman açık" ve "Asla" listeleri var.
- Pencere değiştirici (Command+Tab) ve yerleştirme yardımcısı pencereleri gerçek en-boy oranıyla, düzenli satırlar halinde gösteriyor; tam ekran video önizlemeleri düzgün.
- Yerleştirme yardımcısında tarayıcılar önce, sonra en son kullanılanlar; boş alana tıklayınca o taraf boş kalır.
- Başka ekrandan büyütülmüş pencere (ör. tarayıcı) seçilince doğru boyuta yerleşiyor.
- İki ekranın ortak kenarında önizleme 40 pt bantta çıkıyor. İsteğe bağlı "Ekran kenarında yapış" Ayarlar'da (varsayılan kapalı).

## 0.7.6 — Küçük düzeltmeler

- Küçük hatalar düzeltildi.
- Yeni kurulumda pencere boşluğu varsayılan olarak 4 pt.
- Kurulumda Ekran Kaydı izni de soruluyor (pencere değiştirici küçük resimleri için, isteğe bağlı).
- Kaldırınca macOS döşeme kenar boşluğu ayarı, Tunluk'tan önceki haline dönüyor.
- İsteğe bağlı: macOS'un Fn+Control+ok kısayolları Tunluk'un boşluk ayarıyla yerleşebilir (Ayarlar'dan açılır, varsayılan kapalı).

## 0.7.5 — İlk açık kaynak sürümü

- Kaynak kod GPLv3 altında katkıya açıldı.
- Pencere değiştirici kapandığında önizlemeler ve arama metni temizleniyor.
- Tanıtım ekranı geçici veri deposu kullanıyor. Yerel gezinme ve çevrimdışı çalışma kontrolleri eklendi.
- Sürükleme ve ekranlar arası yerleştirme davranışları düzeltildi.
- Bu sürüm kaynak kod olarak dağıtılıyor. Derleme talimatları README dosyasında.
