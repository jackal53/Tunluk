# Test raporu

## 0.7.10 hazırlığı (2026-12-21) — gerçek sonuçlar

Ortam: macOS 27.2, yalnız Command Line Tools (Xcode yok). `swift test` / tam XCTest **çalıştırılamadı**: CLT'de XCTest yok.

| Ne | Komut | Sonuç |
|---|---|---|
| Güvenlik birim testleri | `python3 -m unittest discover -s security -p 'test_*.py'` | 44/44 geçti (önceki 40 + 4 yeni; yeni workflow testi alt testlerle her bypass'ı ayrı dener). Öncesi: 40'tan 1'i başarısız (`test_repo_clean`, 7 bulgu). |
| Ağ denetimi | `python3 security/network_audit.py` | 0 bulgu (öncesi 7). |
| TunlukCore mantık testleri | `scripts/run_core_tests.py` (proje dışı yardımcı; XCTest kaynaklarını `swiftc` ile çalıştırır) | 155/155 geçti: 119 mevcut + 36 yeni (`SystemSettingRestoreTests`). Tam XCTest değildir. Pencere boşlukları: özgün değer yoksa kaldırmada `true` yazılır (silmek boşlukları geri getirmiyor — sahibi gerçek Mac'te doğruladı, biz yeniden çalıştırmadık); köşe yarıçapı yine anahtarı siler. Zincirleme başarısız yazmalarda (A→B✗→C✗) Tunluk'un önceki değerleri sınırlı `acceptedWritten` kümesinde tutulur. |
| Sürüm derlemesi | `bash scripts/build_app.sh` | Derlendi ve imza doğrulandı (yerel "Tunluk Dev"). Uygulama kurulmadı/açılmadı. |
| Bench dağıtımda var mı | release derleme + `nm`/`strings` | Yok: `Bench` sembolü, `TUNLUK_BENCH`, `tunluk_render` 0 eşleşme; kurulu 0.7.9 ikilisinde de 0. `Bench.swift` ve çağrıları `#if tunluk_dev` içinde, `build_app.sh` bu bayrağı vermiyor. |
| CI (`.github/workflows/ci.yml`) | — | **Çalıştırılmadı** (GitHub'a gönderilmedi). `macos-26` + Xcode 26.6 seçimi runner-images README'sinden doğrulandı, iş akışının kendisi doğrulanmadı. |

Çalıştırılmayan / doğrulanmayan:
- Tam XCTest (`swift test`): Xcode gerekir; CI'da çalışacak şekilde ayarlandı ama hiç koşmadı.
- Kaldırmada macOS ayarlarının gerçek geri yüklenmesi (`CFPreferences`): testler sahte depoyla; gerçek `com.apple.WindowManager` / genel alan elle denenmedi. Kenar boşluğu anahtarı silindiğinde macOS'un davranışı doğrulanmadı.
- Manuel UX senaryoları (aşağıdaki tablo) bu turda çalıştırılmadı.

## Otomatik (TunlukCore, XCTest)
28 Kasım 2026'da Mac'te `swift test` çalıştırıldı. Etkin Command Line Tools kurulumunda `XCTest` bulunamadığı için `TunlukCoreTests` derlenemedi ve hiçbir test çalışmadı. Tam Xcode seçildiğinde komut yeniden çalıştırılmalı.
Kod incelemesi (derleyicisiz, 2026-11-25): 2 kesin derleme hatası bulundu ve düzeltildi; test beklentileri elle yeniden hesaplandı, hepsi tutarlı.
Açık risk: sürükleme başında AX ile boyut/konum değiştirmenin (restore) bazı uygulamalarda geri sıçraması — elle test edilmeli.

## Geçici mantık kontrolü (2026-11-26)
XCTest olmadığı için alt kenar üçte bir senaryoları geçici bir `swiftc` programıyla çalıştırıldı: 11/11 geçti.

## Manuel UX testleri
Durum: **kısmen** (2026-11-26, macOS 27.2.1): sol/sağ yarı ve alt yarı (eski davranış) yerleşimi logda doğrulandı; alt kenar üçte bir bölgeleri logda algılandı, proje sahibi davranışı onayladı. Aşağıdaki senaryolar henüz tek tek yapılmadı.

| Senaryo | Sonuç |
|---|---|
| Kenara yavaş yaklaşma (Finder, tarayıcı) | – |
| Kenara hızlı yaklaşma | – |
| Kenara değmeden bırakma | – |
| Önizlemeden vazgeçme (geri çekme / Esc) | – |
| Köşeler arası hızlı geçiş | – |
| Art arda farklı yerleşim → restore orijinal boyut | – |
| Yerleşik pencereyi sürükleme → eski boyut, imleç yerinde | – |
| Metin seçme / sekme sürükleme / scrollbar yanlış tetiklemiyor | – |
| Kenardan yeniden boyutlandırma yanlış tetiklemiyor | – |
| İki monitör ortak sınırı: geçiş vs. yerleşim | – |
| Min. boyutlu pencere (ör. Sistem Ayarları) | – |
| Tarayıcı ve çok süreçli uygulamalar | – |
| macOS kenar döşemesi açıkken çakışma uyarısı | – |

## 0.7.0 test turu (4 bölüm, kod okuma + birim testi; canlı elle test yapılmadı)

# Rapor 1 — Bölüm 1 (sürükle-yerleştir çekirdeği)

## Düzeltilenler
1. **WindowSwitchLogic.ordered: MRU listesinde tekrarlı id çökmesi** → önem: orta (Dictionary(uniqueKeysWithValues:) tekrarda trap eder) → düzeltme: `uniquingKeysWith` (ilk/en yeni sıra kazanır) → doğrulama: test (testDuplicateMRUIdsDoNotCrashAndKeepFirstRank).
2. **ordered karşılaştırıcısı tekrarlı id'de katı sıralama değil** (a==b ve front ise true dönüyordu) → önem: düşük → düzeltme: aynı id için offset sırası → doğrulama: test (testDuplicateEntriesAreStable).

## İncelendi, hata bulunmadı (kod okuma; canlı doğrulanmadı)
- EdgeDetector (köşe/üçte bir/histerezis/paylaşımlı kenar, negatif koordinat), Geometry.flip/display(at:), ensureVisible, Restore (tutamaç oranı, sığdırma), RestoreStore, LayoutEngine, Neighbors.linkedFrame/adjacent, SnapBar.hit/frame/activationRect, DragStateMachine.
- DragController: mouseUp kaçması (watchdog 2 tik + sonraki mouseDown endGesture), Esc iptali, geç başlama (lateStart), paylaşımlı kenar bekleme, Düzen paneli hücre bırakma, ertelenmiş geri yükleme kaydı iadesi: tutarlı.
- Windows/Preview/SnapBarController: sorun yok.

## Notlar (değişiklik yapılmadı)
- Neighbors.fillRemaining: doc "öndeki pencere karar verir" diyor ama kod, probe'u kapsayan ama uygun olmayan ön pencereyi atlayıp arkadaki uygun pencereyi seçiyor. Mevcut test (testFillRemainingPicksQualifyingWindow) bunu bilerek istiyor; davranış tasarım kararı, dokunulmadı. Tam ekran pencere arkadaki %30 pencereyi örtüyorsa yanlış "kalan alan" doldurabilir (düşük).
- Başka dosyada gereken düzeltme yok.

Test: 45/45 geçti, release arm64 derleme tamam.

# Rapor 2 — Pencere değiştirici (Bölüm 2)

1. Bulgu: Hızlı aç/kapa döngülerinde her `open()` seri kuyruğa bir `collect()` ekliyor; yavaş uygulamada (AX 0,15 sn zaman aşımı, 0,4 sn bütçe) bayat taramalar birikip güncel açılışı geciktirir. `collect` içindeki `Task.isCancelled` DispatchQueue'da hep false (ölü kod).
   Önem: orta. Düzeltme: `generation` kilitli bir yansımayla (`isCurrentGeneration`) arka kuyruktan okunuyor; bayat açılışta tarama hiç başlamıyor. Doğrulama: derleme geçti; manuel test yok.
2. Bulgu: Kullanıcı yüklenme bitmeden Cmd+Space ile aramaya girince, tarama sonucu seçimi ve `navigationSteps`'i sıfırlıyordu. Önem: düşük. Düzeltme: aramadaysa seçim `clampedSelection` ile korunuyor. Doğrulama: derleme.
3. Bulgu: `Dictionary(uniqueKeysWithValues:)` (open, renderDebug) yinelenen kimlikte çöker. Önem: düşük (olası değil). Düzeltme: `uniquingKeysWith`. Doğrulama: derleme.
4. Bulgu: `activate()` yanıtsız uygulamada (rol okuma `.cannotComplete`) 5+ AX yazısını ardışık zaman aşımıyla deniyor (~1 sn), seri activation kuyruğunu tıkıyor (MRU kaydı da gecikir). Önem: orta. Düzeltme: `.cannotComplete/.notImplemented` ise yalnızca `NSRunningApplication.activate()`. Doğrulama: derleme.

İncelenip sorun görülmeyenler: tap timeout/yeniden etkinleştirme (`tapDisabled*` → enable + cancel + health), modifier bırakma (tap flagsChanged + global/local monitor + 50 ms zamanlayıcı), pendingCommit 2,5 sn zaman aşımı, kapanan uygulamada activate (nil kontrolleri), küçük resim önbelleği (refresh'te ids ile süzülüyor, 640/1280 px sınırı), SpacesInfo kilidi.

Notlar: TEST_PLAN'daki "Q ve W kısayolları" bu dosyalarda yok (özellik, eklenmedi). WindowSwitchLogic.swift için değişiklik gerekmedi. Public imzalar değişmedi. Görsel/etkileşim testi yapılmadı (uygulama başlatılmadı).

# Bölüm 3 — Yerleştirme yardımı (PlacementAssistController.swift)

Bulgu → önem → düzeltme → doğrulama

1. Izgara küçük kartlar / boş alan (yarım bölge 756x945'te 4 sütun) → orta (görsel) → sütun sayısı, kaydırmasız sığan en büyük kartı (maks 320 genişlik, 16:10 sahne) verecek şekilde seçiliyor; sığmazsa eski yoğunluk + kaydırma; kartlar yatayda da ortalanıyor → render: 4 pencere 2x2 büyük kartlar (sa3.png).
2. "Dolu hücre" tespiti yalnızca seçilebilir adaylara bakıyordu; hariç tutulan uygulama/kendi pencere bir hücreyi dolduruyorsa hücre boş sanılıp panel üstüne açılıyordu → orta → doluluk tüm pencerelerden (yerleştirilen hariç) hesaplanıyor → derleme.
3. Ekran düzeni (didChangeScreenParameters) ve Space değişimi panelleri eski konumda/Space'te bırakıyordu → orta → iki bildirim gözlemcisi eklendi, dismiss()'te kaldırılıyor.
4. Shift+Tab ters yöne gitmiyordu; Cmd/Ctrl/Opt+tuşlar yutuluyordu; işlenmeyen tuş sistem bip'i veriyordu → düşük → panel.key (keyCode, modifiers) aldı; Cmd/Ctrl/Opt geçiyor, Shift+Tab geri, keyDown no-op.
5. Kartlara ilk tıklama (acceptsFirstMouse) garanti değildi → düşük → true.
6. Panel tam ekran Space'inde görünmeyebilir → düşük → collectionBehavior [.fullScreenAuxiliary].
İncelenip sorun görülmeyenler: AX↔AppKit çevirisi (Geometry.flip, primaryHeight = screens[0], çoklu ekranda doğru); monitör/timer/preview temizliği ve yeniden girişli dismiss (ended nil'lenip completion tek sefer); pick sonrası hücre/panel indeks tutarlılığı; yeni sürükleme = global mouseDown ile kapanır; panel seviyesi .floating, hücreler visibleFrame içinde olduğundan menü çubuğuyla çakışmaz.
Açık/not: DragController değişikliği gerekmedi. Kapanma yolları ve klavye canlı denenmedi (kural: tuş/tık gönderilmez); yalnızca derleme + render doğrulandı.

# Rapor 4 — Uygulama kabuğu

1. Menü çubuğu simgesi Ayarlar'dan "Etkin" kapatılınca soluk kalmıyordu (refresh yalnızca menüden/izin değişince çağrılıyordu).
   Önem: düşük-orta. Düzeltme: MenuBarController, UserDefaults "enabled" anahtarını KVO ile izleyip refresh() çağırıyor (deinit'te kaldırılıyor; sürükleme sırasında AX çağrısı yok, yalnızca anahtar değişince).
   Doğrulama: kod okuma; derleme WindowSwitcher.swift:808'deki geçici hata yüzünden tamamlanamadı (benim dosyalarımda hata yok).
2. Intro WKWebView yüklenemez/içerik süreci çökerse "Başla" 22 sn sonra çıkıyordu (siyah ekran).
   Önem: orta-düşük. Düzeltme: Coordinator'a didFail / didFailProvisionalNavigation / webViewWebContentProcessDidTerminate eklendi → finished().
3. build_app.sh: `security ... | grep -q` + pipefail imza kimliği tespitini yanlış negatif yapabilir (SIGPIPE) → sessiz ad-hoc imza (izin her derlemede sıfırlanır). Düzeltme: çıktı değişkene alınıp here-string ile grep. `bash -n` OK.
## İncelenip sorun bulunmayanlar
- WKUserContentController retain döngüsü: dismantleNSView removeScriptMessageHandler yapıyor; pencere kapanınca contentViewController=nil → dismantle çalışır. OK.
- Adım dizinleme (clamped), Geç/Başla, pencere kapanınca onboardingDone=true (tasarım). Kapatıp erken çıkılırsa izin istemi sonraki açılışta.
- Legacy göç: Settings lazy, göç önce çalışır; onboardingDone ve NS*/Apple* atlanır; bayrakla tek sefer. OK. (Eski domain boşsa bayrak yazılmaz, her açılışta ucuz kontrol — zararsız.)
- snapAssistEnabled varsayılan true, Ayarlar VM yazma/okuma tutarlı. Info.plist 0.7.0 / About ve menü sürümü bundle'dan. build_app.sh Logo.png, intro.html, icns kopyalıyor.
- İzin akışı: AX iptali dağıtık bildirimle yakalanır, drag.stop + waitForTrust; zamanlayıcılar invalidate ediliyor.
## Not (başka dosya)
- WindowSwitcher.swift:808 geçici derleme hatası (eşzamanlı düzenleme).
