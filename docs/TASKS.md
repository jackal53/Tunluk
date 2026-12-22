# Tasks

## Phase 1
- [x] TunlukCore: geometry, layouts, edge detection + hysteresis, shared border, restore, state machine
- [x] Tunluk: menu bar, permission flow, drag detection, preview, commit, restore, Esc cancel
- [x] Unit tests written
- [x] Settings window (SwiftUI) written — awaiting visual check
- [ ] `swift test` passed on a Mac (requires Xcode)
- [x] `.app` built and launched on a Mac (2026-11-26)
- [x] Bottom edge: one third / two thirds (2026-11-26)
- [ ] Is the menu option "Bottom edge → thirds" saved to settings
- [ ] Manual UX tests (list in TEST_REPORT.md)

## Next
- [ ] Test for conflict with Mission Control triggering at the top edge
- [ ] Measure trigger distance using a screen recording
- [ ] Undo (revert the last snap)
- [ ] Settings window

## To fix (2026-11-26, after first real use)
- [ ] Preview too dark/heavy (navy block) → lighter, glass effect, thin accent border
- [ ] Does the preview stay on screen after drop? (appears left open in the screenshot) — check + guarantee hiding
- [ ] Preview animation smoothness (window frame animation → layer animation)
- [ ] Returning to the old size: any jump / cursor left outside
- [ ] Layout panel position/size, opening sensitivity
- [ ] Linked resizing: difficulty grabbing the shared edge
- [ ] Top edge: conflict with Mission Control
- [ ] Esc cancel (may require Input Monitoring permission)
- [ ] Shared border between two monitors (dwell time)
- [ ] Is the signing certificate installed, does the permission persist across builds

## Notes for the next stage (2026-12-21)
- [ ] **Intel support:** the 0.7.9 source built as an arm64 + x86_64 Universal Binary in an independent test; however, an x86_64 warning appeared for `libswiftCompatibilityPacks.a`. Distribution is currently arm64 only (`build_app.sh --arch arm64`). Before moving to Universal, the source of the warning and operation on Intel must be tested.
- [ ] **Signing:** `codesign --deep` will not be used (inner components must be signed individually, inside out). `build_app.sh` currently does not use `--deep`.
- [ ] **make_dmg.sh risk:** `make_dmg.sh` first calls `build_app.sh` and rebuilds the app. If a DMG is made after producing a Developer ID-signed/notarized `.app`, the signed output is overwritten by the rebuilt unsigned/differently signed copy. In the distribution work, the DMG step must be separated from the build (it should take the ready `.app` and only package it), and the signature must be verified after packaging.
