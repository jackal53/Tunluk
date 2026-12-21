# Mimari (PoC 0.1)

```
TunlukCore (saf Swift, test edilebilir)          Tunluk (AppKit + Accessibility)
├─ Geometry      koordinat çevirme, ekran,     ├─ AppDelegate      yaşam döngüsü, izin takibi
│                ensureVisible                 ├─ DragController   InputEngine + DragDetection +
├─ Layout        SnapZone, LayoutEngine        │                   SnapEngine koordinatörü
├─ EdgeDetector  kenar/köşe/hysteresis/        ├─ Windows          WindowServer (CGWindowList),
│                ortak sınır, VelocityTracker  │                   AXWindow (AccessibilityManager)
├─ Restore       RestorePlacement, RestoreStore├─ PreviewController PreviewRenderer
└─ DragStateMachine                            ├─ MenuBarController
                                               └─ System           Permissions, Settings,
                                                                   DisplayManager, LoginItem, NativeTiling
```
Spec'teki 21 modül 2 hedefte birleştirildi: PoC için ayrı modüller gereksiz soyutlama olurdu. Faz 2'de ihtiyaç doğdukça ayrılır.

## Tek koordinat sistemi
Her şey **global sol-üst** (Quartz/AX/CGWindowList ile aynı). Cocoa'nın sol-alt koordinatı yalnızca iki noktada çevrilir: `DisplayManager.displays()` ve `PreviewController.show()` (`Geometry.flip`).

## State machine
`idle → potentialDrag → dragging ⇄ previewActive(zone) → (mouseUp) commit → idle`; `Esc → cancelled`.
`Restoring` ve `SnapCommitted` anlık eylemler (geçişlerde yapılır), saklanan durum değil.

## Sürükleme algılama (yanlış tetiklemeye karşı)
1. mouse-down: event'teki pencere numarası → CGWindowList'te layer 0 (normal pencere) mi, bizim mi değil mi.
2. potentialDrag: en fazla 16 ms'de bir yalnızca o pencerenin bounds'u okunur.
   - boyut değişti → kenardan yeniden boyutlandırma → bırak
   - konum değişti, boyut aynı → **gerçek pencere taşıma**
   - imleç 40 pt gitti ama pencere kımıldamadı → metin seçimi / slider / sekme → bırak
3. dragging: sadece matematik (EdgeDetector). AX yok, sorgu yok.

## Maliyet modeli
| An | İş |
|---|---|
| Boşta | 0 timer, 0 polling (izin yoksa 1,5 sn'lik izin bekleme timer'ı) |
| Her tıklama | 1 tekil CGWindowList sorgusu |
| Taşıma başlangıcı | 1 AX pencere bulma (+ restore varsa 2 AX set) |
| Sürükleme | saf hesap + önizleme animasyonu |
| Bırakma | 3 AX set + 1 okuma + 120 ms sonra 1 doğrulama |

## Algılama modeli
- Dış kenar: giriş 30 pt, çıkış 45 pt (hysteresis).
- Köşe: kenar boyunca köşeye 80 pt (aktifken 110 pt).
- Ortak monitör sınırı: 4 pt + 0,28 sn bekleme (dwell) → niyet anlaşılmadan diğer ekrana geçişi bozmaz.
- Adaptif (deneysel, kapalı): hızlı yaklaşma 45 pt, yavaş/hassas 15 pt, kenardan hızla uzaklaşırken tetikleme yok.
