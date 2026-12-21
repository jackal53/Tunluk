<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/logo.gif"><source media="(prefers-color-scheme: light)" srcset="docs/images/logo-light.gif"><img src="docs/images/logo-light.gif" width="200" alt="Tunluk logo"></picture></p>

<p align="center"><picture><source media="(prefers-color-scheme: dark) and (max-width: 600px)" srcset="docs/images/hero-narrow.svg"><source media="(prefers-color-scheme: light) and (max-width: 600px)" srcset="docs/images/hero-narrow-light.svg"><source media="(prefers-color-scheme: dark)" srcset="docs/images/hero.svg"><source media="(prefers-color-scheme: light)" srcset="docs/images/hero-light.svg"><img src="docs/images/hero-light.svg" width="100%" alt="Tunluk. Windows, exactly where you want them."></picture></p>

<p align="center">Tunluk is a macOS menu bar app for arranging windows and switching between them.</p>

<p align="center"><a href="https://github.com/jackal53/Tunluk/releases/download/v0.7.9/Tunluk-0.7.9.dmg"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/button.svg"><source media="(prefers-color-scheme: light)" srcset="docs/images/button-light.svg"><img src="docs/images/button-light.svg" width="208" alt="Download for Mac"></picture></a></p>

<p align="center">
  <a href="https://github.com/jackal53/Tunluk/releases/latest"><img src="https://img.shields.io/github/v/release/jackal53/Tunluk?label=release&color=F08A24" alt="Latest release"></a>
  <a href="https://github.com/jackal53/Tunluk/releases"><img src="https://img.shields.io/github/downloads/jackal53/Tunluk/total?color=58A6FF" alt="Downloads"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-lightgrey?logo=apple" alt="macOS 13 or later">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/jackal53/Tunluk?color=56D364" alt="GPLv3 license"></a>
  <a href="https://github.com/jackal53/Tunluk/stargazers"><img src="https://img.shields.io/github/stars/jackal53/Tunluk?style=flat&color=FFD33D" alt="GitHub stars"></a>
</p>

<p align="center"><strong>Tunluk 0.7.9</strong> · macOS 13+ · Apple Silicon · <a href="LICENSE">GPLv3</a> · <a href="#installation">Installation</a></p>

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/demo.gif"><source media="(prefers-color-scheme: light)" srcset="docs/images/demo-light.gif"><img src="docs/images/demo-light.gif" width="560" alt="Windows snapping into place, then switching with Command and Tab"></picture></p>

<p align="center"><picture><source media="(prefers-color-scheme: dark) and (max-width: 600px)" srcset="docs/images/features-narrow.svg"><source media="(prefers-color-scheme: light) and (max-width: 600px)" srcset="docs/images/features-narrow-light.svg"><source media="(prefers-color-scheme: dark)" srcset="docs/images/features.svg"><source media="(prefers-color-scheme: light)" srcset="docs/images/features-light.svg"><img src="docs/images/features-light.svg" width="100%" alt="Snap: drag to an edge. Switch: Command Tab through every window. Scroll: hold the middle button to scroll. Private: no network, no analytics."></picture></p>

<p align="center"><picture><source media="(prefers-color-scheme: dark) and (max-width: 600px)" srcset="docs/images/layouts-narrow.svg"><source media="(prefers-color-scheme: light) and (max-width: 600px)" srcset="docs/images/layouts-narrow-light.svg"><source media="(prefers-color-scheme: dark)" srcset="docs/images/layouts.svg"><source media="(prefers-color-scheme: light)" srcset="docs/images/layouts-light.svg"><img src="docs/images/layouts-light.svg" width="100%" alt="Seven layouts: halves, 65/35, 35/65, thirds, half plus two, quarters, full"></picture></p>

## Why Tunluk

Tunluk was made by a graphic designer, working with Claude, who wanted every window to land exactly where it was meant to.

- **Precise.** Seven considered layouts, a live preview before you release, and a window that returns to its old size when you drag it away.
- **Complete.** The Command+Tab switcher lists every window, not just every app, each with a live preview.
- **Quiet.** Public macOS APIs only, no network, no analytics, free under GPLv3.

If Tunluk saves you a few clicks, a ⭐ helps other Mac users find it.

## Installation

1. [Download Tunluk for Mac](https://github.com/jackal53/Tunluk/releases/download/v0.7.9/Tunluk-0.7.9.dmg) and open the DMG.
2. Drag **Tunluk** into **Applications**, then open it from there.
3. Grant **Accessibility** access so Tunluk can move and resize windows.
4. On macOS 14 or later, you can also allow **Screen Recording** for window previews. Without it, the switcher shows app icons instead.

> **First launch** · Tunluk 0.7.9 uses an ad hoc signature and has no Apple Developer ID signature or notarization. macOS may block it from opening. See [Apple’s guide to opening apps safely](https://support.apple.com/en-us/102445).

## Using Tunluk

- **Arrange windows.** Drag a window to a screen edge, check the preview and release. Press Esc to cancel. After snapping one window, choose another to fill the remaining space.
- **Restore a window.** Drag it away from its snapped position to bring back its previous size.
- **Switch windows.** Press ⌘ Tab to cycle through windows. Change the shortcut or disable Tunluk’s switcher in Settings.
- **Scroll with the middle button (beta).** Enable this option in Settings, then hold the middle mouse button and move the mouse in a browser.

Open Settings from the menu bar to adjust window spacing, exclude apps, start Tunluk at login or switch between English and Turkish.

To remove Tunluk, choose **Settings → About → Uninstall Tunluk**.

## Privacy

Tunluk works offline and collects no analytics. It uses keyboard and mouse events for shortcuts, window placement and optional scrolling. Preferences and window layouts stay on your Mac. See the [network policy](security/NETWORK_POLICY.md).

## Contributing

Tunluk is maintained by one developer. I'm not accepting code or translation pull requests at the moment. Bug reports and ideas are welcome in [Discussions](https://github.com/jackal53/Tunluk/discussions).

**Türkçe:** Tunluk’u tek başıma geliştiriyorum. Şimdilik kod ve çeviri katkısı kabul etmiyorum. Hata bildirimlerini ve fikirlerini [Discussions](https://github.com/jackal53/Tunluk/discussions) bölümünde paylaşabilirsin.

## License

© 2026 Ali K. · [GNU GPL version 3 only](LICENSE). Tunluk comes without warranty. The bundled Three.js library retains its [MIT license and copyright notice](Resources/intro/intro.html).
