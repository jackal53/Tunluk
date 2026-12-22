# Decisions

| # | Decision | Rationale | Reversible |
|---|---|---|---|
| D1 | Swift Package + script for the .app (no Xcode project) | Editable from this environment too, diffable; if an Xcode project is wanted it opens with `swift package` | Yes |
| D2 | Min. macOS 13 | `SMAppService` login item | Yes |
| D3 | Global events: `NSEvent` global monitor, not CGEventTap | Passive, sufficient; no need to modify events | Yes |
| D4 | Private `_AXUIElementGetWindow` is not used | Spec: public API only. Identity from the event field + CGWindowList, matched by AX frame | Yes |
| D5 | Preview = separate NSPanel, just below the dragged window | The real window is not resized while dragging; the window stays above the preview | Yes |
| D6 | Early detection **on, 30 pt** by default; adaptive **off** by default | Spec: adaptive should not be the default until proven | Yes |
| D7 | Bottom edge off by default | Dock area; the bottom edge is usually unused | Yes |
| D8 | No snap animation (place instantly) | Moving frame by frame via AX is jittery and slow; to be evaluated with measurements in Phase 2 | Yes |
| D9 | The built-in macOS tiling setting is not changed, only warned about | Do not change a system setting without the user's permission | Yes |
| D10 | Restore with proportional x | A proportional position feels more natural | Yes |
| D11 | With the bottom edge on: one third, sliding to the middle gives two thirds (D7 default unchanged) | Requested by the project owner (2026-11-26); replaced the bottom half | Yes |
| D12 | Carbon `RegisterEventHotKey` for the window switcher; while open, a temporary Esc hotkey and AppKit modifier monitors | The Tab key does not reach the front app; no CGEventTap needed; drag input unchanged | Yes |
| D13 | Thumbnails use ScreenCaptureKit `SCScreenshotManager` on macOS 14+; icon without permission | Public API, asynchronous refresh and a safe fallback without permission | Yes |
| D14 | Only for the Command + Tab preset, public `CGEvent.tapCreate` (first `.cghidEventTap`, then session) is used; other presets stay on Carbon. The tap callback only decides whether to consume and dispatches the work to the main thread | A Carbon hotkey cannot reliably take Command+Tab from the system; the event must be consumed so the macOS switcher does not open. Public API, requires Accessibility permission; if the tap cannot be created, a warning in Settings and fallback to Carbon | Yes |
| D15 | Minimized, hidden and other-desktop windows are badged; the selected window's large preview is shown in a separate panel from a capture, without raising the real window | The public API does not give the desktop number; windows not visible to AX are listed when found with CG `.optionAll`. Switching to a CG-only window activates the app; switching desktops depends on the macOS setting | Yes |
| D16 | Snap assist after a drop uses the switcher's window catalog and thumbnail capture. Each empty cell is a separate nonactivating panel. | The same layout, gap and restore rules are preserved. | Yes |
| D17 | Linked resizing, uninstall and preview decisions are tested inside TunlukCore with provider protocols. | AX, process, Trash and screen capture operations stay in the app layer. | Yes |
| D18 | Sticky display edges: a CGEventTap (`EdgeTap`) open only during a drag; when the hold starts the cursor is moved to the edge once with `CGWarpMouseCursorPosition` and detached from the mouse with `CGAssociateMouseAndMouseCursorPosition(0)` (the window also stays at the edge); raw deltas accumulate to drive pushing/pulling back, `event.location` stays at the hold point. It is always reattached on drop, pull-back, push-through, tap disable, gesture end and app quit (idempotent, 0.25 s safety timer) | Writing only `event.location` does not hold the cursor (or the window): the window crossed to the other display and the preview diverged from the result. The logic is in the pure `EdgeBarrier` (TunlukCore); if the tap cannot be created, the old behavior applies; fast drags are not touched. On drop, the zone of the held display is applied | Yes (can be turned off in Settings) |
