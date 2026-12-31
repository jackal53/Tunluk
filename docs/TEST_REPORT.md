# Test report

## 0.8.0 build 65 (2026-12-31)

Environment: macOS 27.3.1, SDK 27.3, Apple Silicon.

Automated: 272 XCTests, 76 security tests, the network audit, the standalone checks and a Gitleaks directory scan passed.

A live switcher check selected the intended window from three test windows with the same title and restored a minimized window. Automated checks covered stale previews after permission changes and filtering Safari helper windows.

Limitations and remaining checks:

- Live Safari card count, frame timing, permission changes, scrolling and uninstall.
- VoiceOver, windows on other desktops, multiple displays and refresh rates such as 165 Hz.
- Three or more identical windows of an app that ignores raise requests in the background: Tunluk brings the app forward and tries again. That second try has only been checked in unit tests.
- An app whose response time to raise requests varies widely (tested with random delays up to 0.6 seconds) can still end on the wrong identical window.
- This ad hoc build lacks Developer ID signing and notarization. Gatekeeper rejected it during local assessment.

## 0.7.10 preparation (2026-12-21) — actual results

Environment: macOS 27.2, Command Line Tools only (no Xcode). `swift test` / full XCTest **could not be run**: CLT has no XCTest.

| What | Command | Result |
|---|---|---|
| Security unit tests | `python3 -m unittest discover -s security -p 'test_*.py'` | 44/44 passed (previous 40 + 4 new; the new workflow test tries each bypass separately with subtests). Before: 1 of 40 failed (`test_repo_clean`, 7 findings). |
| Network audit | `python3 security/network_audit.py` | 0 findings (7 before). |
| TunlukCore logic tests | `scripts/run_core_tests.py` (helper outside the project; runs the XCTest sources with `swiftc`) | 155/155 passed: 119 existing + 36 new (`SystemSettingRestoreTests`). Not a full XCTest. Window gaps: if there was no original value, `true` is written on uninstall (deleting does not bring the gaps back — the owner verified this on a real Mac, we did not rerun it); corner radius still deletes the key. On chained failed writes (A→B✗→C✗), Tunluk's earlier values are kept in the bounded `acceptedWritten` set. |
| Release build | `bash scripts/build_app.sh` | Built and signature verified (local "Tunluk Dev"). The app was not installed/launched. |
| Is Bench in the distribution | release build + `nm`/`strings` | No: `Bench` symbol, `TUNLUK_BENCH`, `tunluk_render` 0 matches; also 0 in the installed 0.7.9 binary. `Bench.swift` and its calls are inside `#if tunluk_dev`, and `build_app.sh` does not pass this flag. |
| CI (`.github/workflows/ci.yml`) | — | **Not run** (not pushed to GitHub). The `macos-26` + Xcode 26.6 choice was verified from the runner-images README; the workflow itself was not verified. |

Not run / not verified:
- Full XCTest (`swift test`): requires Xcode; configured to run in CI but has never run.
- Actual restoration of macOS settings on uninstall (`CFPreferences`): tests use a fake store; the real `com.apple.WindowManager` / global domain was not tried by hand. macOS behavior when the edge gap key is deleted was not verified.
- Manual UX scenarios (table below) were not run in this round.

## Automated (TunlukCore, XCTest)
`swift test` was run on a Mac on 28 November 2026. Because `XCTest` was not found in the active Command Line Tools installation, `TunlukCoreTests` did not compile and no tests ran. The command should be rerun once full Xcode is selected.
Code review (without a compiler, 2026-11-25): 2 definite compile errors were found and fixed; test expectations were recalculated by hand, all consistent.
Open risk: changing size/position (restore) via AX at the start of a drag may bounce back in some apps — needs manual testing.

## Temporary logic check (2026-11-26)
Without XCTest, the bottom edge thirds scenarios were run with a temporary `swiftc` program: 11/11 passed.

## Manual UX tests
Status: **partial** (2026-11-26, macOS 27.2.1): left/right half and bottom half (old behavior) snapping was verified in the log; bottom edge third zones were detected in the log and the project owner approved the behavior. The scenarios below have not yet been done one by one.

| Scenario | Result |
|---|---|
| Slow approach to an edge (Finder, browser) | – |
| Fast approach to an edge | – |
| Dropping without touching the edge | – |
| Abandoning the preview (pull back / Esc) | – |
| Fast movement between corners | – |
| Successive different snaps → restore original size | – |
| Dragging a snapped window → old size, cursor stays in place | – |
| Text selection / tab dragging / scrollbar does not false-trigger | – |
| Resizing from an edge does not false-trigger | – |
| Shared border between two monitors: crossing vs. snapping | – |
| Window with a minimum size (e.g. System Settings) | – |
| Browsers and multi-process apps | – |
| Conflict warning while macOS edge tiling is on | – |

## 0.7.0 test round (4 parts, code reading + unit tests; no live manual testing)

# Report 1 — Part 1 (drag-and-snap core)

## Fixed
1. **WindowSwitchLogic.ordered: crash on a duplicate id in the MRU list** → severity: medium (Dictionary(uniqueKeysWithValues:) traps on duplicates) → fix: `uniquingKeysWith` (first/newest rank wins) → verification: test (testDuplicateMRUIdsDoNotCrashAndKeepFirstRank).
2. **The ordered comparator was not a strict ordering with duplicate ids** (returned true when a==b and front) → severity: low → fix: offset order for the same id → verification: test (testDuplicateEntriesAreStable).

## Reviewed, no bug found (code reading; not verified live)
- EdgeDetector (corner/third/hysteresis/shared edge, negative coordinates), Geometry.flip/display(at:), ensureVisible, Restore (grab ratio, fitting), RestoreStore, LayoutEngine, Neighbors.linkedFrame/adjacent, SnapBar.hit/frame/activationRect, DragStateMachine.
- DragController: missed mouseUp (watchdog 2 ticks + endGesture on the next mouseDown), Esc cancel, late start (lateStart), shared edge dwell, layout panel cell drop, returning the deferred restore record: consistent.
- Windows/Preview/SnapBarController: no problems.

## Notes (no changes made)
- Neighbors.fillRemaining: the doc says "the front window decides", but the code skips a front window that covers the probe but does not qualify and picks a qualifying window behind it. The existing test (testFillRemainingPicksQualifyingWindow) deliberately expects this; the behavior is a design decision and was not touched. If a full-screen window covers a 30% window behind it, the "remaining area" may be filled incorrectly (low).
- No fix needed in other files.

Tests: 45/45 passed, release arm64 build OK.

# Report 2 — Window switcher (Part 2)

1. Finding: in rapid open/close cycles each `open()` adds a `collect()` to the serial queue; with a slow app (AX 0.15 s timeout, 0.4 s budget) stale scans pile up and delay the current open. `Task.isCancelled` inside `collect` is always false on a DispatchQueue (dead code).
   Severity: medium. Fix: `generation` is read from the background queue through a locked mirror (`isCurrentGeneration`); a stale open never starts its scan. Verification: build passed; no manual test.
2. Finding: if the user entered search with Cmd+Space before loading finished, the scan result reset the selection and `navigationSteps`. Severity: low. Fix: while searching, the selection is preserved with `clampedSelection`. Verification: build.
3. Finding: `Dictionary(uniqueKeysWithValues:)` (open, renderDebug) crashes on a duplicate identity. Severity: low (unlikely). Fix: `uniquingKeysWith`. Verification: build.
4. Finding: `activate()` on an unresponsive app (role read `.cannotComplete`) attempts 5+ AX writes with consecutive timeouts (~1 s), blocking the serial activation queue (the MRU record is delayed too). Severity: medium. Fix: on `.cannotComplete/.notImplemented`, only `NSRunningApplication.activate()`. Verification: build.

Reviewed with no problems: tap timeout/re-enable (`tapDisabled*` → enable + cancel + health), modifier release (tap flagsChanged + global/local monitor + 50 ms timer), pendingCommit 2.5 s timeout, activate on a closed app (nil checks), thumbnail cache (filtered by ids on refresh, 640/1280 px limit), SpacesInfo lock.

Notes: the "Q and W shortcuts" in TEST_PLAN are not in these files (a feature, not added). No change needed for WindowSwitchLogic.swift. Public signatures unchanged. No visual/interaction testing (app not launched).

# Part 3 — Snap assist (PlacementAssistController.swift)

Finding → severity → fix → verification

1. Small cards in the grid / empty space (4 columns in a 756x945 half zone) → medium (visual) → the column count is chosen to give the largest card that fits without scrolling (max 320 width, 16:10 stage); if it does not fit, the old density + scrolling; cards are also centered horizontally → render: 4 windows as 2x2 large cards (sa3.png).
2. "Occupied cell" detection only looked at selectable candidates; if an excluded app/own window filled a cell, the cell was thought empty and a panel opened on top of it → medium → occupancy is computed from all windows (except the placed one) → build.
3. Screen layout (didChangeScreenParameters) and Space changes left panels at the old position/Space → medium → added two notification observers, removed in dismiss().
4. Shift+Tab did not go backwards; Cmd/Ctrl/Opt+keys were swallowed; unhandled keys made a system beep → low → panel.key takes (keyCode, modifiers); Cmd/Ctrl/Opt pass through, Shift+Tab goes back, keyDown no-op.
5. The first click on cards (acceptsFirstMouse) was not guaranteed → low → true.
6. The panel might not appear in a full-screen Space → low → collectionBehavior [.fullScreenAuxiliary].
Reviewed with no problems: AX↔AppKit conversion (Geometry.flip, primaryHeight = screens[0], correct on multiple displays); monitor/timer/preview cleanup and reentrant dismiss (ended is nil-ed so completion runs once); cell/panel index consistency after pick; a new drag closes it via global mouseDown; panel level .floating, cells are within visibleFrame so no clash with the menu bar.
Open/note: no DragController change needed. Dismiss paths and keyboard were not tried live (rule: no keys/clicks are sent); only build + render were verified.

# Report 4 — App shell

1. The menu bar icon did not stay dimmed when "Enabled" was turned off in Settings (refresh was only called from the menu or on permission changes).
   Severity: low-medium. Fix: MenuBarController observes the UserDefaults "enabled" key via KVO and calls refresh() (removed in deinit; no AX calls during a drag, only when the key changes).
   Verification: code reading; the build could not finish due to a temporary error at WindowSwitcher.swift:808 (no errors in my files).
2. If the intro WKWebView failed to load or its content process crashed, "Start" appeared only after 22 s (black screen).
   Severity: medium-low. Fix: added didFail / didFailProvisionalNavigation / webViewWebContentProcessDidTerminate to Coordinator → finished().
3. build_app.sh: `security ... | grep -q` + pipefail can give a false negative when detecting the signing identity (SIGPIPE) → silent ad-hoc signing (permission reset on every build). Fix: capture output in a variable and grep it with a here-string. `bash -n` OK.
## Reviewed with no problems found
- WKUserContentController retain cycle: dismantleNSView calls removeScriptMessageHandler; on window close contentViewController=nil → dismantle runs. OK.
- Step indexing (clamped), Skip/Start, onboardingDone=true on window close (by design). If closed and quit early, the permission prompt comes at the next launch.
- Legacy migration: Settings is lazy, migration runs first; onboardingDone and NS*/Apple* are skipped; once, guarded by a flag. OK. (If the old domain is empty the flag is not written, a cheap check on every launch — harmless.)
- snapAssistEnabled defaults to true, Settings VM write/read consistent. Info.plist 0.7.0 / About and menu version from the bundle. build_app.sh copies Logo.png, intro.html, icns.
- Permission flow: AX revocation is caught by the distributed notification, drag.stop + waitForTrust; timers are invalidated.
## Note (another file)
- Temporary build error at WindowSwitcher.swift:808 (concurrent edit).
