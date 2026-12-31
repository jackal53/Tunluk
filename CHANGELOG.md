# Changelog

## 0.8.0 (build 65) — 2026-12-31

**Setup and controls**

- Setup now ends with a summary of what is enabled and which apps Tunluk can control, with a clear "Finish without permission" choice.
- The menu bar pause command now says that it pauses snapping and scrolling, and Settings explains when and why they are off.
- The Excluded Apps page now shows when an exclusion suspends an app's "Always on" scrolling rule.
- Switches that are off are easier to see in the light theme, and setup now uses the same switches as Settings.

**Window switcher and snap assist**

- Choosing a minimized window now waits for macOS to restore it before raising it.
- If a switcher shortcut cannot be registered, Settings says which direction is affected and offers Retry.
- The switcher does less repeated work while you search and select.
- Thumbnail storage is capped at 48 MiB. Tunluk discards stale capture requests and removes cached previews when it detects that a window no longer allows capture or its sharing status is unknown.
- The switcher displays confirmed windows while checking untitled windows, reducing duplicate Safari cards on first use.
- When several windows look alike, Tunluk checks which one moved to the front. Clicking a card or choosing it with VoiceOver preserves that choice while the list loads.
- Control+Option shortcuts pass through switcher search so VoiceOver can use them.
- Switcher and snap assist cards now have accessibility labels and actions for VoiceOver.

**Resizing, tiling and scrolling**

- Linked resizing skips further updates to an unresponsive app after a timeout.
- The keyboard listener for tiling runs only while the option is on.
- Updated how middle-button scrolling calculates acceleration and direction changes.

**macOS settings and uninstall**

- Restoring the macOS settings that Tunluk changed now checks the result, and asks first when it cannot confirm that Tunluk made the change.
- Uninstall checks that the app reached the Trash before removing settings, reports anything it could not remove, and resets the permissions Tunluk used.

**Packaging**

- The GPLv3 license is included inside the app.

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
