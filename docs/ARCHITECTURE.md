# Architecture

The diagram and tables below describe the drag-to-snap core from the first prototype. The window switcher, keyboard tiling, middle-button scrolling and linked resizing were added later; see [DECISIONS.md](DECISIONS.md). Drag to snap observes the mouse with `NSEvent` monitors, while the switcher (Command + Tab), sticky display edges, keyboard tiling and middle-button scrolling use `CGEvent` taps.

```
TunlukCore (pure Swift, testable)                Tunluk (AppKit + Accessibility)
├─ Geometry      coordinate conversion, screen,├─ AppDelegate      lifecycle, permission tracking
│                ensureVisible                 ├─ DragController   coordinator of InputEngine +
├─ Layout        SnapZone, LayoutEngine        │                   DragDetection + SnapEngine
├─ EdgeDetector  edge/corner/hysteresis/       ├─ Windows          WindowServer (CGWindowList),
│                shared border, VelocityTracker│                   AXWindow (AccessibilityManager)
├─ Restore       RestorePlacement, RestoreStore├─ PreviewController PreviewRenderer
└─ DragStateMachine                            ├─ MenuBarController
                                               └─ System           Permissions, Settings,
                                                                   DisplayManager, LoginItem, NativeTiling
```
The 21 modules in the spec were merged into 2 targets: separate modules would have been unnecessary abstraction for a PoC. They will be split in Phase 2 as needed.

## Single coordinate system
Everything is **global top-left** (same as Quartz/AX/CGWindowList). Cocoa's bottom-left coordinates are converted in only two places: `DisplayManager.displays()` and `PreviewController.show()` (`Geometry.flip`).

## State machine
`idle → potentialDrag → dragging ⇄ previewActive(zone) → (mouseUp) commit → idle`; `Esc → cancelled`.
`Restoring` and `SnapCommitted` are instantaneous actions (performed during transitions), not stored states.

## Drag detection (guarding against false triggers)
1. mouse-down: window number in the event → is it layer 0 (a normal window) in CGWindowList, and is it ours or not.
2. potentialDrag: only that window's bounds are read, at most once every 16 ms.
   - size changed → resizing from an edge → drop
   - position changed, size unchanged → **real window move**
   - cursor moved 40 pt but the window did not → text selection / slider / tab → drop
3. dragging: math only (EdgeDetector). No AX, no queries.

## Cost model
| Moment | Work |
|---|---|
| Idle | 0 timers, 0 polling (without permission, a 1.5 s permission-wait timer) |
| Every click | 1 single CGWindowList query |
| Move start | 1 AX window lookup (+ 2 AX sets if restoring) |
| Dragging | pure computation + preview animation |
| Drop | 3 AX sets + 1 read + 1 verification 120 ms later |

## Detection model
- Outer edge: enter 30 pt, exit 45 pt (hysteresis).
- Corner: within 80 pt of the corner along the edge (110 pt while active).
- Shared monitor border: 4 pt + 0.28 s dwell → does not disrupt moving to the other display before intent is clear.
- Adaptive (experimental, off): fast approach 45 pt, slow/precise 15 pt, no trigger when moving quickly away from the edge.
