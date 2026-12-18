# Kararlar

| # | Karar | Gerekçe | Geri alınabilir mi |
|---|---|---|---|
| D1 | Swift Package + script ile .app (Xcode projesi yok) | Bu ortamdan da düzenlenebilir, diff'lenebilir; Xcode projesi istenirse `swift package` ile açılır | Evet |
| D2 | Min. macOS 13 | `SMAppService` login item | Evet |
| D3 | Global olay: `NSEvent` global monitor, CGEventTap değil | Pasif, yeterli; olay değiştirmeye ihtiyaç yok | Evet |
| D4 | Private `_AXUIElementGetWindow` kullanılmaz | Spec: yalnızca public API. Kimlik event alanı + CGWindowList'ten, eşleştirme AX çerçevesiyle | Evet |
| D5 | Önizleme = ayrı NSPanel, sürüklenen pencerenin hemen altında | Gerçek pencere sürüklerken yeniden boyutlanmaz; pencere önizlemenin üstünde | Evet |
| D6 | Erken algılama varsayılan **açık, 30 pt**; adaptif varsayılan **kapalı** | Spec: adaptif kanıtlanana kadar varsayılan olmasın | Evet |
| D7 | Alt kenar varsayılan kapalı | Dock bölgesi; alt kenar genelde kullanılmaz | Evet |
| D8 | Yerleşim animasyonu yok (anında yerleştir) | AX ile kare kare taşıma titrek ve yavaş; Faz 2'de ölçülerek değerlendirilecek | Evet |
| D9 | macOS yerleşik döşeme ayarı değiştirilmez, sadece uyarılır | Sistem ayarını kullanıcı izni olmadan değiştirmemek | Evet |
| D10 | Restore oransal x | Oransal konum daha doğal | Evet |
| D11 | Alt kenar açıkken: üçte bir, ortaya kaydırınca üçte iki (D7 varsayılanı değişmedi) | Proje sahibi istedi (2026-11-26); alt yarının yerini aldı | Evet |
| D12 | Pencere değiştiricide Carbon `RegisterEventHotKey`; açıkken geçici Esc hotkey ve AppKit modifier izleyicileri | Tab tuşu ön uygulamaya gitmez; CGEventTap gerekmez; sürükleme girişi değişmez | Evet |
| D13 | Küçük resimde macOS 14+ ScreenCaptureKit `SCScreenshotManager`; izin yoksa simge | Public API, asenkron yenileme ve izinsiz güvenli geri dönüş | Evet |
| D14 | Command + Tab ön ayarında yalnızca bu ön ayar için public `CGEvent.tapCreate` (önce `.cghidEventTap`, sonra session) kullanılır; diğer ön ayarlar Carbon kalır. Tap geri çağrısı yalnızca tüketme kararı verir, işi ana iş parçacığına yollar | Carbon hotkey Command+Tab'ı sistemden güvenilir biçimde alamaz; macOS değiştiricisinin açılmaması için olayın tüketilmesi gerekir. Public API, Erişilebilirlik izni gerekir; tap kurulamazsa Ayarlar'da uyarı ve Carbon'a geri dönüş | Evet |
| D15 | Küçültülmüş, gizli ve diğer masaüstü pencereleri rozetlenir; seçili pencerenin üst önizlemesi gerçek pencereyi öne almadan yakalamayla ayrı panelde gösterilir | Public API masaüstü numarasını vermez; AX'de görünmeyen pencereler CG `.optionAll` ile bulunabildiğinde listelenir. CG-only pencereye geçişte uygulama etkinleştirilir; masaüstü geçişi macOS ayarına bağlıdır | Evet |
| D16 | Yerleştirme yardımı bırakma sonrası değiştiricinin pencere kataloğunu ve küçük resim yakalamasını kullanır. Her boş hücre ayrı bir nonactivating paneldir. | Aynı düzen, boşluk ve geri yükleme kuralları korunur. | Evet |
| D17 | Bağlı boyutlandırma, kaldırma ve önizleme kararları TunlukCore içinde sağlayıcı protokolleriyle sınanır. | AX, süreç, Çöp Sepeti ve ekran yakalama işlemleri uygulama katmanında kalır. | Evet |
