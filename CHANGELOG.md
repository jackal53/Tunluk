# Changelog

## 0.8.0 (build 60) — Unreleased local candidate

- Size the switcher before presentation and reuse the current search results during selection.
- Read each app icon once per scan and skip redundant thumbnail lookups.
- Stop superseded preview requests, release expired capture metadata and monitor permission loss while collecting windows.
- Physical frame pacing and leak attribution remain under investigation.

## 0.8.0 (build 59) — Unreleased local candidate

- Window lookups and switcher scans stop issuing requests after their time budgets. A late macOS reply can still delay completion.
- Each thumbnail cache evicts the oldest entries to stay within 48 MiB of estimated image storage. This excludes temporary captures, the selected overlay and other app memory.
- The switcher settings identify failed shortcut registrations and offer a retry. A working direction remains available.

### Built-in display — local measurement

One Command+Tab trial on the built-in display yielded 650 matched frames. The p99 interval between consecutive frame lifetime endpoints was 16.67 ms. Instruments flagged five hitches, four within the first second. The slowest interval was 100 ms. This is a single run under profiling and disk pressure.

### 165 Hz hardware validation — pending

A 165 Hz external display was detected during the build 58 baseline. That observation does not establish frame pacing. Before claiming 165 Hz support, measure delivered scroll frames, stalls and direction changes on physical hardware with this candidate. Keep synthetic input results separate.

## 0.7.12 — Permissions on macOS 27.3

- Accessibility permission works on macOS 27.3: Tunluk asks for it the classic way (all apps), and dragging, keyboard tiling and middle-button scrolling start as soon as it is granted, without a restart.
- The permission guide also says you can press + and pick Tunluk in Applications.
- Apps Tunluk is not allowed to control no longer show a placement preview or catch the middle button.
- If only some apps are allowed, Settings and onboarding show a button to change it.
- The window switcher asks for Screen Recording (for thumbnails) only when you turn previews on.

## 0.7.11 — Cleaner snap assist

- Snap assist no longer offers windows it can’t place: hidden helper windows that some apps keep off-screen (for example a second, empty “Claude” card) are left out.

## 0.7.10 — Simplified Chinese and safer uninstall

- Simplified Chinese language support: onboarding, Settings, menu bar and window switcher (Settings → General → Language). Chinese translation: AeroCrafter.
- The window corner rounding setting was removed from the stable release (experimental; beta only). Rounding you set earlier is restored via macOS System → Reset all, or when you uninstall.
- The author name is now "AliK" everywhere (About, README, app info).
- Uninstalling now correctly restores the macOS settings Tunluk changed; settings you changed afterwards are left alone, and a Terminal command is shown for any setting that cannot be restored.

## 0.7.9 — Onboarding and light appearance

- Settings follows the system light/dark appearance. Onboarding is dark by default and can be switched to light with the sun/moon button at the top right. All onboarding content now sits inside the corner lines. README images also match GitHub's light theme.
- Added a Middle-button scrolling switch to the "Choose your preferences" onboarding step (off by default), with a short note on where it works, that it is automatically off in games and design/3D apps, and how to turn it off in Settings.

## 0.7.8 — New Settings and menu

- Rebuilt the menu bar menu: a status header with logo and on/off switch (updates live without closing the menu), a "Place" submenu that puts the front app's window in a half, corner, full screen or center, per-app "Turn off in", a timed "Pause" (1 hour / until tomorrow; also checked on wake and launch) and "Resume now". "About Tunluk" was removed from the menu (it is in Settings). A small dot appears on the menu bar icon while paused or when a permission is missing.
- Redesigned the Settings window: grouped cards, a description under each setting, and a Snapping page split into sections. Middle-button scrolling moved to its own page; the "Drag to snap" master switch is on the Snapping page. Window Switcher has a labeled size picker and a "Permissions" card, the "Appearance" page is now "macOS System", and the Uninstall button is in a "Danger zone" card.
- The Window Switcher size preview is a miniature panel; the macOS System page has animated previews for tiling gap and corner rounding. Clearer descriptions of Tunluk's window gap versus the macOS tiling gap.

## 0.7.7 — Smoother switching

- Middle-button scrolling now works by default in every app while the pointer is over scrollable content. Games, design/3D/video apps, full-screen windows and clicks on buttons or toolbars are skipped automatically. Settings has "Always on in" and "Never in" lists.
- The window switcher (Command+Tab) and snap assist show windows at their true aspect ratio in tidy rows; full-screen video previews render correctly.
- Snap assist lists browsers first, then the most recently used; clicking empty space leaves that side empty.
- Picking a maximized window (e.g. a browser) from another display now snaps it to the correct size.
- On the shared edge of two displays, the preview appears within a 40 pt band. Optional "Sticky display edges" in Settings (off by default).

## 0.7.6 — Small fixes

- Fixed minor bugs.
- New installs default to a 4 pt window gap.
- Onboarding also asks for Screen Recording permission (optional, for window switcher thumbnails).
- Uninstalling returns the macOS tiling margin setting to its state before Tunluk.
- Optional: macOS's Fn+Control+arrow shortcuts can use Tunluk's gap setting (enable in Settings, off by default).

## 0.7.5 — First open-source release

- Source code opened to contributions under GPLv3.
- Previews and search text are cleared when the window switcher closes.
- The intro screen uses a non-persistent data store. Added local navigation and offline operation checks.
- Fixed dragging and cross-display snapping behavior.
- This release is distributed as source code. Build instructions are in the README.
