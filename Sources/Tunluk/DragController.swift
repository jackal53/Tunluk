import AppKit
import ApplicationServices
import TunlukCore

extension AXWindow: WindowWriting {}

/// Turns global mouse events into snap previews and window placements.
///
/// Cost model (see docs/ARCHITECTURE.md):
/// - every mouse-down: one cheap CGWindowList lookup for a single window id;
/// - until a real window move is proven: window bounds at most every 16 ms;
/// - while dragging: pure math only (no AX, no window-server queries);
/// - AX calls happen once at drag start (find + optional restore) and once at commit.
final class DragController {
    private let settings: Settings
    private let preview = PreviewController()
    private var machine = DragStateMachine()
    private var detector = EdgeDetector()
    private var velocity = VelocityTracker()
    private var store = RestoreStore()
    private var pendingVerifications: [CGWindowID: DispatchWorkItem] = [:]
    private var generation = 0
    private var spaceObserver: NSObjectProtocol?
    private var displays: [DisplayInfo] = []
    private var monitors: [Any] = []
    private var screenObserver: NSObjectProtocol?
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    // Per-gesture state
    private var windowID: CGWindowID?
    private var pid: pid_t = 0
    private var initialFrame: CGRect = .zero
    private var mouseDownPoint: CGPoint = .zero
    private var lastBoundsQuery: TimeInterval = 0
    private var ax: AXWindow?
    private var originalFrame: CGRect?
    private var current: Detection?
    private var escapeMonitor: Any?
    /// When the pointer first travelled far while the window had not moved yet.
    private var travelledSince: TimeInterval?
    private var pendingDwell: Detection?
    private var dwellWork: DispatchWorkItem?
    private var lastPoint: CGPoint = .zero
    /// Sticky display edge: tap exists only during a drag; `barrierHeld` is true while the cursor is held at a seam.
    private let edgeTap = EdgeTap()
    private var barrierHeld = false
    private var currentTarget: CGRect?
    /// Other windows' frames (front-to-back), fetched once per gesture for fill-remaining.
    private var neighborFrames: [CGRect]?

    /// Cursor grab offset after restore-on-drag; checked at mouse-up.
    private struct RestoreFix {
        let grab: CGPoint
        let before: CGRect      // window frame before the restore
        let cursor: CGPoint     // cursor at drag start
    }
    private var restoreFix: RestoreFix?
    /// Apps that keep their own grab offset during a system window drag (multi-process
    /// browsers): resizing them mid-drag leaves the cursor outside the window, so for these
    /// the restore is applied once, at the drop point.
    private let deferredRestoreOverride = UserDefaults.standard.stringArray(forKey: "restoreAtDropApps").map(Set.init)
    private var browserCache: [String: Bool] = [:]
    /// True for multi-process browsers whose engine framework ships a renderer helper app
    /// (Contents/Frameworks/<X>.framework/Versions/Current/Helpers/<X> Helper (Renderer).app).
    /// Detected from the bundle layout, cached per bundle id; no hard-coded app list.
    private func defersRestore(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier else { return false }
        if let override = deferredRestoreOverride { return override.contains(id) }
        if let cached = browserCache[id] { return cached }
        var result = false
        if let frameworks = app.bundleURL?.appendingPathComponent("Contents/Frameworks"),
           let items = try? FileManager.default.contentsOfDirectory(atPath: frameworks.path) {
            for fw in items where fw.hasSuffix(".framework") {
                let helpers = frameworks.appendingPathComponent(fw).appendingPathComponent("Versions/Current/Helpers").path
                if let apps = try? FileManager.default.contentsOfDirectory(atPath: helpers),
                   apps.contains(where: { $0.hasSuffix("Helper (Renderer).app") }) { result = true; break }
            }
        }
        browserCache[id] = result
        return result
    }
    /// Restore waiting for mouse-up (deferred app, or a correction that the app overrode).
    private var dropRestore: (size: CGSize, grabRatioX: CGFloat, grabY: CGFloat)?

    /// Runs only while a gesture is active; recovers from a missed mouse-up.
    private var watchdog: Timer?
    private var watchdogMisses = 0

    // Layout panel (at the top centre)
    private let snapBar = SnapBarController()
    private var barDisplay: DisplayInfo?
    private var assist: PlacementAssistController?
    private var barLayout: Int?
    private var barUnit: CGRect?

    /// Neighbours being resized together with the window under the mouse.
    private struct Link: LinkedNeighbor {
        let id: CGWindowID
        let window: AXWindow
        let initial: CGRect
        let edge: Edge
        var last: CGRect
        var loss: NeighborLoss?
        var pid: pid_t { window.pid }
    }
    private var links: [Link] = []
    private var linkedPIDsWithEnhancedUI: Set<pid_t> = []
    private var resizing = false

    private(set) var isRunning = false

    init(settings: Settings) { self.settings = settings }

    func start() {
        guard !isRunning else { return }
        store.load(RestorePersistence.load())
        refreshDisplays(prune: true)
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
                                                     handler: { [weak self] e in self?.handle(e) }) {
            monitors.append(m)
            isRunning = true
        } else {
            logger.error("Drag monitor registration failed")
            return
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshDisplays(prune: false) }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.cancelGesture() }
        logger.info("drag monitoring started")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        assist?.dismiss()
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        if let o = screenObserver { NotificationCenter.default.removeObserver(o) }
        screenObserver = nil
        if let o = spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        spaceObserver = nil
        cancelAllVerifications()
        endGesture()
        logger.info("drag monitoring stopped")
    }

    private func refreshDisplays(prune: Bool) {
        let fresh = DisplayManager.displays()
        guard prune || fresh != displays else { return }
        let active = barDisplay ?? Geometry.display(at: lastPoint, in: displays)
        displays = fresh
        stopEdgeBarrier()
        // Never reinterpret a stale panel click on release. Other displays may
        // change without invalidating a drag whose geometry is still intact.
        if resizing || (machine.isTracking && active.map { !fresh.contains($0) } == true) {
            cancelGesture()
        }
        // Each delayed placement also checks its exact display before writing.
        // Display changes (sleep, unplug) can hide live windows from the list:
        // prune only at start, and never when it would drop most records.
        guard prune, let live = WindowServer.liveWindowIDs(), !live.isEmpty else { return }
        let before = store.count
        var trial = store
        trial.retainOnly(live)
        guard (before - trial.count) * 2 <= before else {
            return
        }
        if trial.count != before { store = trial; persistStore() }
    }

    private func cancelAllVerifications() {
        generation &+= 1
        pendingVerifications.values.forEach { $0.cancel() }
        pendingVerifications.removeAll()
    }

    private func isExcluded(pid: pid_t) -> Bool {
        guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return false }
        return settings.excludedBundleIDs.contains(bundle)
    }

    private func persistStore() { RestorePersistence.save(store.export()) }

    // MARK: events

    private func handle(_ e: NSEvent) {
        guard let cg = e.cgEvent else { return }
        let p = cg.location
        switch e.type {
        case .leftMouseDown:
            cancelAllVerifications()
            assist?.dismiss()
            if settings.enabled { mouseDown(cg, at: p) } else { endGesture() }
        case .leftMouseDragged: mouseDragged(at: p, time: e.timestamp)
        case .leftMouseUp: mouseUp(at: p, time: e.timestamp)
        default: break
        }
    }

    private func mouseDown(_ cg: CGEvent, at p: CGPoint) {
        endGesture()
        var id = CGWindowID(clamping: cg.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))
        if id == 0 { id = CGWindowID(clamping: cg.getIntegerValueField(.mouseEventWindowUnderMousePointer)) }
        guard id != 0 else { return }   // no full window-list query on mouse-down
        let info = WindowServer.info(id)
        guard let info, info.layer == 0, info.pid != ownPID else { return }
        windowID = info.id
        pid = info.pid
        initialFrame = info.bounds
        mouseDownPoint = p
        lastBoundsQuery = 0
        travelledSince = nil
        machine.mouseDown(onWindow: true)
    }

    private func mouseDragged(at p: CGPoint, time: TimeInterval) {
        lastPoint = p
        if !settings.enabled, machine.phase != .idle || resizing { endGesture(); return }
        switch machine.phase {
        case .potentialDrag:
            guard time - lastBoundsQuery >= 0.05, let id = windowID,
                  hypot(p.x - mouseDownPoint.x, p.y - mouseDownPoint.y) >= 4 else { return }
            lastBoundsQuery = time
            guard let b = WindowServer.info(id)?.bounds else { machine.notAWindowDrag(); return }
            if !Geometry.sizeNear(b.size, initialFrame.size, tolerance: 1) {
                machine.notAWindowDrag()   // user is resizing from an edge
                beginLinkedResize(current: b, time: time)
            } else if b.origin != initialFrame.origin {
                beginDragging(currentFrame: b, cursor: p, time: time)
            } else if hypot(p.x - mouseDownPoint.x, p.y - mouseDownPoint.y) > 40 {
                // A quick or slow-to-respond window can lag behind the pointer, so
                // give it time before deciding this is text selection, a slider/tab…
                let since = travelledSince ?? time
                travelledSince = since
                if time - since >= 0.3 {
                    machine.notAWindowDrag()
                }
            }
        case .dragging, .previewActive:
            velocity.add(p, at: time)
            update(at: p)
        default:
            if resizing { syncLinkedResize(time: time) }
        }
    }

    // MARK: connected resizing (two windows side by side share a border)

    private func beginLinkedResize(current: CGRect, time: TimeInterval) {
        guard settings.linkedResize, let id = windowID, canControl(pid),
              WindowServer.info(id)?.pid == pid else { return }
        displays = DisplayManager.displays()
        let others = WindowServer.onScreenNormalWindows(excludingPID: ownPID).filter { $0.id != id }
        // Only neighbours on the dragged window's display.
        let region = Geometry.display(at: CGPoint(x: initialFrame.midX, y: initialFrame.midY), in: displays)?.frame
        let found = Neighbors.adjacent(to: initialFrame, candidates: others.map(\.bounds), gap: CGFloat(settings.gap),
                                       region: region)
        for (index, edge) in found {
            let w = others[index]
            guard canControl(w.pid), others.filter({ $0.pid == w.pid && Geometry.isNear($0.bounds, w.bounds) }).count == 1,
                  w.pid != pid || !Geometry.isNear(current, w.bounds) else { continue }
            let center = CGPoint(x: w.bounds.midX, y: w.bounds.midY)
            guard let axw = AXWindow.find(pid: w.pid, at: center, matching: w.bounds),
                  let actual = axw.frame, Geometry.isNear(actual, w.bounds),
                  !links.contains(where: { CFEqual($0.window.element, axw.element) }), axw.isResizable else { continue }
            if !linkedPIDsWithEnhancedUI.contains(w.pid), AXWindow.disableEnhancedUI(pid: w.pid) {
                linkedPIDsWithEnhancedUI.insert(w.pid)
            }
            links.append(Link(id: w.id, window: axw, initial: w.bounds, edge: edge, last: w.bounds))
        }
        resizing = !links.isEmpty
        if resizing {
            startWatchdog()
            syncLinkedResize(time: time, force: true)
        }
    }

    private func syncLinkedResize(time: TimeInterval, force: Bool = false) {
        guard let id = windowID, force || time - lastBoundsQuery >= 0.016 else { return }
        lastBoundsQuery = time
        guard settings.linkedResize, canControl(pid), let source = WindowServer.info(id), source.pid == pid,
              links.allSatisfy({ canControl($0.window.pid) && WindowServer.info($0.id)?.pid == $0.window.pid })
        else { endLinkedResize(); return }
        let a = source.bounds
        let gap = CGFloat(settings.gap)
        links = LinkedResizeStep.apply(links) { link in
            Neighbors.linkedFrame(neighbor: link.initial, edge: link.edge,
                                  initialA: initialFrame, currentA: a, gap: gap)
        }
    }

    private func endLinkedResize() {
        guard resizing || !links.isEmpty else { return }
        // Keep restore-on-drag working for windows that were snapped before.
        var changed = false
        if let id = windowID, let source = WindowServer.info(id), source.pid == pid, canControl(pid) {
            changed = store.updateSnappedFrame(windowID: id, to: source.bounds) || changed
        }
        let settled = LinkedResizeStep.settle(links, server: { l in
            guard canControl(l.pid), let info = WindowServer.info(l.id), info.pid == l.pid else { return nil }
            return info.bounds
        }, read: { $0.window.readFrame() })
        for (l, actual) in settled.frames {
            changed = store.updateSnappedFrame(windowID: l.id, to: actual) || changed
            if case .unresponsive(let late) = l.loss, !Geometry.isNear(late, actual) {
                followLateWrite(id: l.id, pid: l.pid, recorded: actual, late: late)
            }
        }
        if changed { persistStore() }
        for pid in linkedPIDsWithEnhancedUI {
            if settled.unresponsive.contains(pid) || AXWindow.enableEnhancedUI(pid: pid) == .unresponsive {
                AXWindow.enableEnhancedUILater(pid: pid)
            }
        }
        linkedPIDsWithEnhancedUI.removeAll()
        links.removeAll()
        resizing = false
    }

    /// The unanswered write may still land when the app wakes up. Only the window server is asked.
    private func followLateWrite(id: CGWindowID, pid: pid_t, recorded: CGRect, late: CGRect,
                                 delays: [TimeInterval] = [1, 2, 4, 8, 16]) {
        guard let delay = delays.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let stored = self.store.record(for: id)?.snappedFrame,
                  let info = WindowServer.info(id), info.pid == pid else { return }
            if LinkedResizeStep.adoptsLateWrite(server: info.bounds, stored: stored, recorded: recorded, late: late) {
                if self.store.updateSnappedFrame(windowID: id, to: info.bounds) { self.persistStore() }
            } else if stored == recorded {
                self.followLateWrite(id: id, pid: pid, recorded: recorded, late: late, delays: Array(delays.dropFirst()))
            }
        }
    }

    /// Shows/hides the layout panel; returns true while one of its cells is the target.
    private func updateSnapBar(at p: CGPoint) -> Bool {
        guard settings.snapBarEnabled, let d = Geometry.display(at: p, in: displays) else {
            hideSnapBar()
            return false
        }
        let bar = SnapBar.frame(on: d.visibleFrame)
        let shown = snapBar.isVisible && barDisplay?.id == d.id
        guard SnapBar.activationRect(bar: bar, shown: shown).contains(p) else {
            hideSnapBar()
            return false
        }
        // Another display sits above this one: the bar lies on the crossing path, so a
        // quick pass through must not open it (the window would lag behind the cursor).
        if !shown {
            let f = d.frame
            let crossing = displays.contains { $0.id != d.id && abs($0.frame.maxY - f.minY) <= 1
                && p.x >= $0.frame.minX && p.x <= $0.frame.maxX }
            let v = velocity.velocity
            if crossing, hypot(v.dx, v.dy) > 400 { return false }
        }
        if !shown {
            // Bar moved to another display (or reappeared): drop stale cell/target.
            if barUnit != nil { barUnit = nil; leaveBarCell() }
            barDisplay = d
            snapBar.show(frame: bar)
        }
        let hit = SnapBar.hit(p, bar: bar)
        snapBar.highlight(hit)
        guard let hit else {
            if barUnit != nil { barUnit = nil; leaveBarCell() }
            return false
        }
        barLayout = hit.layout
        let unit = SnapBar.layouts[hit.layout][hit.cell]
        if barUnit != unit {
            barUnit = unit
            let frame = LayoutEngine.frame(unit: unit, in: d.visibleFrame, gap: CGFloat(settings.gap))
            current = nil
            currentTarget = frame
            machine.zoneChanged(SnapZone.anchorZone(forUnit: unit))
            preview.show(frame: frame, below: windowID)
            Haptics.tick()
        }
        return true
    }

    private func leaveBarCell() {
        currentTarget = nil
        current = nil
        machine.zoneChanged(nil)
        preview.hide()
    }

    private func hideSnapBar(immediately: Bool = false) {
        // Called on every drag event: do nothing when there is nothing to hide.
        guard immediately || barUnit != nil || barDisplay != nil || snapBar.isVisible else { return }
        if barUnit != nil { barUnit = nil; leaveBarCell() }
        if immediately { snapBar.hide(immediately: true) } else { snapBar.hide() }
        barDisplay = nil
        barLayout = nil
    }

    /// Target frame for a zone, honouring "fill the space next to a snapped window".
    private func targetFrame(_ zone: SnapZone, on display: DisplayInfo) -> CGRect {
        let gap = CGFloat(settings.gap)
        let base = LayoutEngine.frame(for: zone, in: display.visibleFrame, gap: gap)
        guard settings.fillRemaining, zone == .leftHalf || zone == .rightHalf, let id = windowID else { return base }
        let others = neighborFrames
            ?? WindowServer.onScreenNormalWindows(excludingPID: ownPID).filter { $0.id != id }.map(\.bounds)
        return Neighbors.fillRemaining(zone: zone, visible: display.visibleFrame, gap: gap, others: others) ?? base
    }

    private func beginDragging(currentFrame: CGRect, cursor: CGPoint, time: TimeInterval, atRelease: Bool = false) {
        if isExcluded(pid: pid) || !Permissions.canControl(pid: pid) {
            machine.notAWindowDrag()
            return
        }
        machine.windowDidMove()
        detector = EdgeDetector(config: settings.edgeConfig())
        assist?.dismiss()
        displays = DisplayManager.displays()   // Dock / menu bar may have changed visibleFrame
        velocity.reset()
        velocity.add(cursor, at: time)
        // At release, only evaluate the target. Leave the window and its restore record
        // alone unless a snap actually commits.
        if atRelease { return }
        startWatchdog()
        startEdgeBarrier()
        guard let id = windowID else { return }
        if let candidate = AXWindow.find(pid: pid, at: cursor, matching: currentFrame),
           uniqueFrame(candidate, id: id) != nil {
            ax = candidate
        }
        originalFrame = initialFrame
        // Snapped chain: keep the true original even when restore cannot run now
        // (no AX window / restore-on-drag off); never overwrite it with a snapped frame.
        if let r = store.record(for: id), r.ownerPID == nil || r.ownerPID == Int32(pid),
           Geometry.sizeNear(r.snappedFrame.size, currentFrame.size, tolerance: 3) {
            originalFrame = r.originalFrame
        }
        // Neighbour frames once per gesture (after restore), so the drag itself never queries the window server.
        defer {
            if settings.fillRemaining {
                neighborFrames = WindowServer.onScreenNormalWindows(excludingPID: ownPID)
                    .filter { $0.id != id }.map(\.bounds)
            }
        }
        // Keep the record when it cannot be used (no AX window / restore off).
        var record: SnapRecord?
        if settings.restoreOnDrag, ax != nil, let existing = store.record(for: id),
           existing.ownerPID == nil || existing.ownerPID == pid,
           Geometry.sizeNear(existing.snappedFrame.size, currentFrame.size, tolerance: 3) {
            record = existing
        }

        if let record {
            originalFrame = record.originalFrame
            if let ax {
                applyRestore(ax: ax, id: id, currentFrame: currentFrame, size: record.originalFrame.size,
                             cursor: cursor, time: time)
                if dropRestore == nil, let measured = ax.frame, Geometry.sizeNear(measured.size, record.originalFrame.size) {
                    store.forget(windowID: id)
                    persistStore()
                }
            }
            return
        }

        // No (valid) record: window may be maximised / snapped by something else.
        guard settings.restoreOnDrag, let ax, ax.isResizable,
              let display = Geometry.display(at: CGPoint(x: initialFrame.midX, y: initialFrame.midY), in: displays)
                ?? Geometry.display(at: cursor, in: displays) else {
            return
        }
        let visible = display.visibleFrame
        guard SnapHeuristics.looksSnapped(initialFrame, visible: visible, gaps: [CGFloat(settings.gap), 0]),
              let size = SnapHeuristics.normalSize(current: currentFrame.size, visible: visible) else {
            return
        }
        let target = RestorePlacement.frame(current: currentFrame, restoreSize: size, cursor: cursor, visible: visible)
        originalFrame = target
        applyRestore(ax: ax, id: id, currentFrame: currentFrame, size: size, cursor: cursor, time: time)
    }

    private func applyRestore(ax: AXWindow, id: CGWindowID, currentFrame: CGRect, size: CGSize,
                              cursor: CGPoint, time: TimeInterval) {
        if let app = NSRunningApplication(processIdentifier: pid), defersRestore(app) {
            let ratio = currentFrame.width > 0 ? (cursor.x - currentFrame.minX) / currentFrame.width : 0.5
            dropRestore = (size, min(max(ratio, 0.05), 0.95), min(max(cursor.y - currentFrame.minY, 8), 40))
            return
        }
        let visible = (Geometry.display(at: cursor, in: displays)
            ?? Geometry.display(at: CGPoint(x: currentFrame.midX, y: currentFrame.midY), in: displays))?.visibleFrame
        let target = RestorePlacement.frame(current: currentFrame, restoreSize: size, cursor: cursor, visible: visible)
        ax.withEnhancedUIDisabled {
            ax.setSize(target.size)
            ax.setPosition(target.origin)
        }
        restoreFix = RestoreFix(grab: CGPoint(x: cursor.x - target.minX, y: cursor.y - target.minY),
                                before: currentFrame, cursor: cursor)
    }

    // At release only: no delayed AX writes while the pointer is moving.
    private func verifyRestore() {
        guard let fix = restoreFix, let id = windowID else { return }
        restoreFix = nil
        let p = lastPoint
        guard let b = WindowServer.info(id)?.bounds else { return }
        let dx = p.x - b.minX - fix.grab.x
        let dy = p.y - b.minY - fix.grab.y
        let outside = p.x < b.minX || p.x > b.maxX
        guard outside || abs(dx) > 8 || abs(dy) > 8 else { return }
        let ratio = fix.before.width > 0 ? min(max((fix.cursor.x - fix.before.minX) / fix.before.width, 0.05), 0.95) : 0.5
        dropRestore = (b.size, ratio, min(max(fix.cursor.y - fix.before.minY, 8), 40))
    }

    // MARK: watchdog (missed mouse-up)

    private func startWatchdog() {
        guard watchdog == nil else { return }
        // The watchdog only runs for confirmed moves and linked resizes.
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, self.escapeMonitor != nil,
                  self.machine.isTracking || self.resizing else { return }
            self.cancelGesture()
        }
        watchdogMisses = 0
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.watchdogTick() }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    private func stopWatchdog() {
        if let monitor = escapeMonitor {
            escapeMonitor = nil
            NSEvent.removeMonitor(monitor)
        }
        watchdog?.invalidate()
        watchdog = nil
        watchdogMisses = 0
    }

    private func watchdogTick() {
        guard machine.isTracking || resizing || snapBar.isVisible else { stopWatchdog(); return }
        if NSEvent.pressedMouseButtons & 1 != 0 { watchdogMisses = 0; return }
        // Two consecutive ticks, so a mouse-up that is merely still queued wins.
        watchdogMisses += 1
        guard watchdogMisses >= 2 else { return }
        logger.info("mouse-up missed; ending gesture without snapping")
        endGesture()
    }

    private func update(at p: CGPoint, useBar: Bool = true) {
        if useBar, updateSnapBar(at: p) { cancelDwell(); return }
        let det = detector.detect(point: p, velocity: velocity.velocity, displays: displays, current: current)

        // Shared display boundary: the user may just be moving to the other
        // screen, so only snap if the pointer rests there briefly.
        // Once a shared-edge preview is showing on this display, moving along the
        // edge (half <-> corner) switches immediately instead of waiting again.
        let alreadyOnSharedEdge = current?.viaSharedEdge == true && current?.displayID == det?.displayID
        // Sticky display edge: while the cursor is held at the seam the zone shows at once. Otherwise the
        // normal 40 pt band + short dwell below still applies, so the preview also appears before the seam.
        if edgeTap.isActive, barrierHeld, let det, det.viaSharedEdge {
            cancelDwell()
            apply(det)
            return
        }
        if let det, det.viaSharedEdge, det != current, !alreadyOnSharedEdge {
            if pendingDwell != det {
                pendingDwell = det
                dwellWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.machine.isTracking else { return }
                    let again = self.detector.detect(point: self.lastPoint, velocity: .zero,
                                                     displays: self.displays, current: self.current)
                    // Still resting in the same display's shared band (possibly nearer a corner).
                    if let again, again.viaSharedEdge, again.displayID == det.displayID {
                        self.apply(again)
                    }
                }
                dwellWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            }
            if current != nil { apply(nil) }
            return
        }
        cancelDwell()
        apply(det)
    }

    private func apply(_ det: Detection?) {
        guard det != current else { return }
        current = det
        machine.zoneChanged(det?.zone)
        if let det, let display = displays.first(where: { $0.id == det.displayID }) {
            let frame = targetFrame(det.zone, on: display)
            currentTarget = frame
            preview.show(frame: frame, below: windowID)
            Haptics.tick()
        } else {
            currentTarget = nil
            preview.hide()
        }
    }

    private func mouseUp(at pRaw: CGPoint, time: TimeInterval) {
        stopWatchdog()
        // Released while the barrier holds: the preview shown is the held display's zone, so judge (and drop)
        // at the hold point, never at wherever the mouse-up event reports.
        var p = pRaw
        if let hp = edgeTap.holdPoint { p = hp }
        barrierHeld = edgeTap.holdPoint != nil   // sync: onChange may still be in flight
        cancelDwell()
        var lateStart = false
        if settings.enabled, machine.phase == .potentialDrag,
           hypot(p.x - mouseDownPoint.x, p.y - mouseDownPoint.y) > 40,
           let id = windowID, let frame = WindowServer.info(id)?.bounds,
           Geometry.sizeNear(frame.size, initialFrame.size, tolerance: 1), frame.origin != initialFrame.origin {
            lateStart = true
            beginDragging(currentFrame: frame, cursor: p, time: time, atRelease: true)
        }
        if resizing { syncLinkedResize(time: lastBoundsQuery, force: true) }
        endLinkedResize()
        // The last drag event may be coalesced away; judge the release position.
        // A late-detected drag never showed the layout panel, so don't drop onto it.
        if machine.isTracking { lastPoint = p; update(at: p, useBar: !lateStart); cancelDwell() }
        let det = current
        let barTarget = barUnit, barDisp = barDisplay, barLayoutAtDrop = barLayout
        let lockedTarget = currentTarget          // exactly what the preview showed
        let zone = machine.mouseUp()
        preview.hide(immediately: true)
        snapBar.hide(immediately: true)
        if zone == nil { verifyRestore() }
        if let zone, barTarget != nil, let barDisp {
            // Layout panel cell: never fall back to a zone frame (fill-remaining would widen it).
            let frame = lockedTarget ?? LayoutEngine.frame(unit: barTarget!, in: barDisp.visibleFrame, gap: CGFloat(settings.gap))
            commit(zone: zone, display: barDisp, target: frame,
                   bar: barLayoutAtDrop.map { (unit: barTarget!, layout: $0) })
        } else if let zone, let det, let display = displays.first(where: { $0.id == det.displayID }) {
            commit(zone: zone, display: display, target: lockedTarget, bar: nil)
        } else if let drop = dropRestore, let ax, let id = windowID {
            let token = generation
            let display = Geometry.display(at: p, in: displays)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self, let display, self.generation == token, self.canControl(ax.pid),
                      NSEvent.pressedMouseButtons & 1 == 0, DisplayManager.displays().contains(display),
                      self.uniqueFrame(ax, id: id) != nil else { return }
                self.applyDropRestore(drop, ax: ax, id: id, at: p)
                if let frame = ax.frame, Geometry.sizeNear(frame.size, drop.size) {
                    self.store.forget(windowID: id)
                    self.persistStore()
                }
            }
        }
        endGesture()
    }

    private func commit(zone: SnapZone, display: DisplayInfo, target explicitTarget: CGRect?,
                        bar: (unit: CGRect, layout: Int)?) {
        guard let id = windowID, canControl(pid), let info = WindowServer.info(id), info.pid == pid else { return }
        let target = explicitTarget ?? targetFrame(zone, on: display)
        let serverFrame = info.bounds
        guard let win = ax ?? AXWindow.find(pid: pid, at: lastPoint, matching: serverFrame) else {
            logger.error("commit failed: no AX window")
            return
        }
        let before = originalFrame ?? original(id: id, frame: initialFrame, pid: pid)
        place(win, id: id, target: target, zone: zone, display: display, before: before, completion: { [weak self] frame in
            guard let self, let frame else { return }
            self.offerAssist(win, id: id, achieved: frame, zone: zone, display: display, bar: bar)
        })
    }

    private func offerAssist(_ win: AXWindow, id: CGWindowID, achieved: CGRect, zone: SnapZone,
                             display: DisplayInfo, bar: (unit: CGRect, layout: Int)?) {
        guard settings.snapAssistEnabled else { return }
        let units: [CGRect]
        if let bar {
            units = PlacementAssistLayout.remaining(in: SnapBar.layouts[bar.layout], filled: bar.unit)
        } else {
            units = PlacementAssistLayout.remaining(after: zone)
        }
        let gap = CGFloat(settings.gap)
        let targets = units.map { (unit: $0, frame: LayoutEngine.frame(unit: $0, in: display.visibleFrame, gap: gap)) }
            .filter { $0.frame.intersection(achieved).width <= 3 || $0.frame.intersection(achieved).height <= 3 }
        guard !targets.isEmpty else { return }
        assist?.dismiss()
        let session = PlacementAssistController()
        assist = session
        session.start(id: id, anchor: win, display: display, targets: targets,
                      excluded: Set(settings.excludedBundleIDs),
                      anchorFrame: { [weak self] in self?.store.record(for: id)?.snappedFrame },
                      restoreFocus: { [weak self] in self?.focus(win, id: id) },
                      onEnd: { [weak self, weak session] in if self?.assist === session { self?.assist = nil } }) { [weak self, weak session] candidate, cell, done in
            guard let self, let session, self.assist === session else { done(false); return }
            self.placeCandidate(candidate, target: cell.frame, zone: .anchorZone(forUnit: cell.unit),
                                display: display, session: session, anchor: win, anchorID: id, completion: done)
        }
    }

    /// Unminimized/unhidden windows are not resolvable at once: retry briefly (6 x 0.15 s).
    private func placeCandidate(_ item: SwitchWindow, target: CGRect, zone: SnapZone, display: DisplayInfo,
                                session: PlacementAssistController, anchor: AXWindow, anchorID: CGWindowID,
                                attempt: Int = 0, completion: @escaping (Bool) -> Void) {
        func retry() {
            guard attempt < 6 else { completion(false); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak session] in
                guard let session, self?.assist === session else { return }
                self?.placeCandidate(item, target: target, zone: zone, display: display,
                                     session: session, anchor: anchor, anchorID: anchorID, attempt: attempt + 1, completion: completion)
            }
        }
        // Access may have changed since the picker opened. Never unhide a denied app.
        guard assist === session, settings.snapAssistEnabled, canControl(item.pid), canControl(anchor.pid),
              DisplayManager.displays().contains(display), !machine.isTracking, !resizing else { completion(false); return }
        if attempt == 0, item.hidden { NSRunningApplication(processIdentifier: item.pid)?.unhide() }
        let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
        guard let element = item.element ?? AXWindow.find(pid: item.pid, at: point, matching: item.frame)?.element else { retry(); return }
        guard !CFEqual(element, anchor.element) else { completion(false); return }
        let win = AXWindow(element: element, pid: item.pid)
        if attempt == 0, item.minimized {
            guard AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success else { completion(false); return }
        }
        guard let frame = win.frame else { retry(); return }
        // Require a unique live AX-to-CG match even for real window IDs.
        let matches = WindowServer.onScreenNormalWindows(excludingPID: ownPID).filter {
            $0.pid == item.pid && Geometry.isNear($0.bounds, frame)
        }
        guard matches.count == 1, let id = matches.first?.id, id != anchorID,
              item.id >= 0xF0000000 || id == item.id else { retry(); return }
        let before = original(id: id, frame: frame, pid: item.pid)
        place(win, id: id, target: target, zone: zone, display: display, before: before,
              active: { [weak self, weak session] in
                  guard let self, let session else { return false }
                  return self.assist === session && self.settings.snapAssistEnabled && self.canControl(anchor.pid)
              }, waitForFinal: true) { [weak self, weak session] result in
            guard let self, let session, self.assist === session else { return }
            completion(result != nil)
            // Only a successful final pick closes its own session. Intermediate
            // picks leave the keyboard on the remaining panel.
            if result != nil, self.assist == nil { self.focus(win, id: id) }
        }
    }

    private func focus(_ win: AXWindow, id: CGWindowID) {
        guard canControl(win.pid), let info = WindowServer.info(id), info.pid == win.pid,
              let frame = win.frame, Geometry.isNear(info.bounds, frame) else { return }
        // Keep focus changes synchronous. Never enqueue a second raise after Escape.
        let app = AXUIElementCreateApplication(win.pid)
        AXUIElementSetMessagingTimeout(app, AXWindow.timeout)
        _ = AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, win.element)
        guard AXUIElementPerformAction(win.element, kAXRaiseAction as CFString) == .success else { return }
        NSRunningApplication(processIdentifier: win.pid)?.activate(options: [])
    }

    private func canControl(_ pid: pid_t) -> Bool {
        isRunning && settings.enabled && pid != ownPID && !isExcluded(pid: pid) && Permissions.canControl(pid: pid)
    }

    // AXWindow.find can return a nearby same-size sibling. Require a single
    // current CG match for the measured AX frame, including the requested ID.
    private func uniqueFrame(_ win: AXWindow, id: CGWindowID) -> CGRect? {
        guard let frame = win.frame, isUnique(frame, pid: win.pid, id: id) else { return nil }
        return frame
    }

    private func isUnique(_ frame: CGRect, pid: pid_t, id: CGWindowID) -> Bool {
        guard !frame.isEmpty else { return false }
        let matches = WindowServer.onScreenNormalWindows(excludingPID: ownPID).filter {
            $0.pid == pid && Geometry.isNear($0.bounds, frame)
        }
        return matches.count == 1 && matches.first?.id == id
    }

    private func original(id: CGWindowID, frame: CGRect, pid: pid_t) -> CGRect {
        guard let record = store.record(for: id), record.ownerPID == nil || record.ownerPID == pid,
              Geometry.sizeNear(record.snappedFrame.size, frame.size, tolerance: 3) else { return frame }
        return record.originalFrame
    }

    // The record and callback are published only after an actual measurement.
    // Normal snaps can offer assist immediately. Picker cells wait for the last
    // check, so a transient success followed by a rejected write stays pickable.
    private func place(_ win: AXWindow, id: CGWindowID, target: CGRect, zone: SnapZone,
                       display: DisplayInfo, before: CGRect, active: @escaping () -> Bool = { true },
                       waitForFinal: Bool = false, completion: @escaping (CGRect?) -> Void = { _ in }) {
        pendingVerifications.removeValue(forKey: id)?.cancel()
        let token = generation
        let original = Geometry.ensureVisible(before, displays: displays)
        var delivered = false
        var constrainedSize: CGSize?
        var acceptedSize = false
        var stall = StallCounter()
        func fixedSize(_ win: AXWindow) -> Bool {
            var settable: DarwinBoolean = false
            return AXUIElementIsAttributeSettable(win.element, kAXSizeAttribute as CFString, &settable) == .success
                && !settable.boolValue
        }
        func check(_ owner: DragController, step: Int) {
            guard owner.generation == token else { return }
            owner.pendingVerifications.removeValue(forKey: id)
            guard active(), owner.canControl(win.pid), !owner.machine.isTracking, !owner.resizing,
                  WindowServer.info(id)?.pid == win.pid, DisplayManager.displays().contains(display),
                  step == 0 || NSEvent.pressedMouseButtons & 1 == 0 else {
                if !delivered { completion(nil) }
                return
            }
            // Nothing more is asked in this pass once a request goes unanswered.
            var unanswered = false
            func heard(_ result: WriteResult) -> Bool {
                if result == .unresponsive { unanswered = true }
                return !unanswered
            }
            func measure() -> CGRect? {
                guard !unanswered else { return nil }
                let read = win.readFrame()
                return heard(read.result) ? read.frame : nil
            }
            var frame = measure().flatMap { owner.isUnique($0, pid: win.pid, id: id) ? $0 : nil }
            if let current = frame, !Geometry.isNear(current, target) {
                let wasOn = AXWindow.disableEnhancedUI(pid: win.pid)
                if heard(win.writePosition(target.origin)) {
                    let sized = win.writeSize(target.size)
                    acceptedSize = sized == .applied
                    if heard(sized) { _ = heard(win.writePosition(target.origin)) }
                }
                frame = measure()
                if let measured = frame, !Geometry.isNear(measured, target) {
                    let origin = LayoutEngine.anchoredOrigin(for: measured.size, target: target, zone: zone,
                                                             visible: display.visibleFrame)
                    if origin != measured.origin, heard(win.writePosition(origin)) {
                        frame = measure()
                    }
                }
                if wasOn {
                    if unanswered { AXWindow.enableEnhancedUILater(pid: win.pid) }
                    else { AXWindow.enableEnhancedUI(pid: win.pid) }
                }
            }
            // One slow answer may be a busy app; two passes in a row means it is stuck.
            if stall.giveUp(unanswered: unanswered) {
                if !delivered { completion(nil) }
                return
            }
            var verified: CGRect?
            if let actual = frame, !actual.isEmpty, let server = WindowServer.info(id), server.pid == win.pid,
               Geometry.isNear(server.bounds, actual) {
                let origin = LayoutEngine.anchoredOrigin(for: actual.size, target: target, zone: zone,
                                                         visible: display.visibleFrame)
                let stable = constrainedSize == actual.size && step == 2
                let constrained = !Geometry.sizeNear(actual.size, target.size)
                    && Geometry.isNear(actual, CGRect(origin: origin, size: actual.size))
                    && (fixedSize(win) || (stable && acceptedSize && actual.width >= target.width - 2
                                           && actual.height >= target.height - 2))
                if Geometry.isNear(actual, target) || constrained { verified = actual }
                constrainedSize = actual.size
            }
            if let achieved = verified, !waitForFinal || step == 2 {
                let record = SnapRecord(originalFrame: original, snappedFrame: achieved,
                                        zone: zone, displayID: display.id, ownerPID: win.pid)
                if owner.store.record(for: id) != record {
                    owner.store.recordSnap(windowID: id, record)
                    owner.persistStore()
                }
                if !delivered { delivered = true; completion(achieved) }
            }
            guard step < 2 else {
                if !delivered { completion(nil) }
                return
            }
            let work = DispatchWorkItem { [weak owner] in
                if let owner { check(owner, step: step + 1) }
            }
            owner.pendingVerifications[id] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (step == 0 ? 0.12 : 0.35), execute: work)
        }
        check(self, step: 0)
    }

    // MARK: keyboard tiling

    /// True when keyboard tiling may place windows of this app.
    func canPlaceFromKeyboard(pid: pid_t) -> Bool {
        isRunning && settings.enabled && pid != ownPID && !isExcluded(pid: pid)
            && !machine.isTracking && machine.phase != .potentialDrag && !resizing
    }

    func beginKeyboardPlacement(screens: [DisplayInfo]) {
        assist?.dismiss()
        cancelAllVerifications()
        displays = screens
    }

    /// Places a window like a drop on the left/right edge. `pair` windows skip fill-remaining
    /// (they are placed as exact halves). Returns false when the window or display is unusable.
    @discardableResult
    func placeFromKeyboard(_ win: AXWindow, id: CGWindowID, zone: SnapZone, pair: Bool, display: DisplayInfo,
                           onVerified: @escaping () -> Void = {}) -> Bool {
        guard canPlaceFromKeyboard(pid: win.pid), canControl(win.pid), let frame = uniqueFrame(win, id: id),
              Geometry.display(at: CGPoint(x: frame.midX, y: frame.midY), in: displays) == display else { return false }
        let gap = CGFloat(settings.gap)
        var target = LayoutEngine.frame(for: zone, in: display.visibleFrame, gap: gap)
        if !pair, settings.fillRemaining, zone == .leftHalf || zone == .rightHalf {
            let others = WindowServer.onScreenNormalWindows(excludingPID: ownPID).filter { $0.id != id }.map(\.bounds)
            target = Neighbors.fillRemaining(zone: zone, visible: display.visibleFrame, gap: gap, others: others) ?? target
        }
        let before = original(id: id, frame: frame, pid: win.pid)
        // The return value means submitted only. A pair must not move the
        // second window until the first has passed its final measurement.
        place(win, id: id, target: target, zone: zone, display: display, before: before,
              waitForFinal: pair) { measured in
            if measured != nil { onVerified() }
        }
        return true
    }

    private func cancelGesture() {
        cancelAllVerifications()
        assist?.dismiss()
        guard machine.isTracking || machine.phase == .potentialDrag || resizing else { return }
        machine.cancel()
        hideSnapBar(immediately: true)
        cancelDwell()
        stopEdgeBarrier()
        endLinkedResize()
        stopWatchdog()
        restoreFix = nil
        dropRestore = nil
        current = nil
        currentTarget = nil
        preview.hide(immediately: true)
        logger.info("gesture cancelled (Esc)")
    }

    private func startEdgeBarrier() {
        guard settings.stickyDisplayEdge, displays.count > 1 else { return }
        edgeTap.onChange = { [weak self] held, point in
            guard let self, self.machine.isTracking else { return }
            self.barrierHeld = held
            self.lastPoint = point
            self.update(at: point)
        }
        if edgeTap.start(displays: displays) { logger.info("edge barrier on") }
    }

    private func stopEdgeBarrier() {
        edgeTap.stop()   // also re-associates the cursor with the mouse
        EdgeTap.restoreAssociation()
        barrierHeld = false
    }

    private func cancelDwell() {
        dwellWork?.cancel()
        dwellWork = nil
        pendingDwell = nil
    }

    /// Puts the restored-size window under the drop point, keeping the relative grab position.
    private func applyDropRestore(_ drop: (size: CGSize, grabRatioX: CGFloat, grabY: CGFloat),
                                  ax: AXWindow, id: CGWindowID, at p: CGPoint) {
        var target = CGRect(x: (p.x - drop.size.width * drop.grabRatioX).rounded(),
                            y: (p.y - drop.grabY).rounded(), width: drop.size.width, height: drop.size.height)
        if let visible = Geometry.display(at: p, in: displays)?.visibleFrame {
            target.size.width = min(target.width, visible.width)
            target.size.height = min(target.height, visible.height)
            target.origin.x = min(max(target.minX, visible.minX), visible.maxX - target.width)
            target.origin.y = min(max(target.minY, visible.minY), visible.maxY - target.height)
        }
        ax.withEnhancedUIDisabled {
            ax.setSize(target.size)
            ax.setPosition(target.origin)
        }
    }

    private func endGesture() {
        dropRestore = nil
        stopWatchdog()
        hideSnapBar(immediately: true)
        cancelDwell()
        stopEdgeBarrier()
        endLinkedResize()
        currentTarget = nil
        neighborFrames = nil
        restoreFix = nil
        preview.hide(immediately: true)
        machine.reset()
        windowID = nil
        ax = nil
        current = nil
        originalFrame = nil
        velocity.reset()
    }
}
