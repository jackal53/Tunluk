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
    private var wasNearBottom = false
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

    /// Cursor grab offset after restore-on-drag; verified for the first few drag events.
    private struct RestoreFix {
        let grab: CGPoint
        let token: Int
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
    /// Record taken for a deferred restore; put back if the gesture ends without the drop restore.
    private var dropRecord: (id: CGWindowID, record: SnapRecord)?
    private var restoreToken = 0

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
    }
    private var links: [Link] = []
    private var linkedPIDsWithEnhancedUI: Set<pid_t> = []
    private var resizing = false

    private(set) var isRunning = false

    init(settings: Settings) { self.settings = settings }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        store.load(RestorePersistence.load())
        refreshDisplays(prune: true)
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
                                                     handler: { [weak self] e in self?.handle(e) }) {
            monitors.append(m)
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            if e.keyCode == 53 { self?.cancelGesture() }   // Esc
        }) {
            monitors.append(m)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshDisplays(prune: false) }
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
        cancelAllVerifications()
        endGesture()
        logger.info("drag monitoring stopped")
    }

    private func refreshDisplays(prune: Bool) {
        assist?.dismiss()
        displays = DisplayManager.displays()
        stopEdgeBarrier()   // seams may have changed: fall back to the plain dwell for the rest of this drag
        // The geometry may have changed under a running drag: drop the old target so the next event recomputes it.
        currentTarget = nil
        if current != nil { apply(nil) }
        cancelAllVerifications()
        // Display changes (sleep, unplug) can hide live windows from the list:
        // prune only at start, and never when it would drop most records.
        guard prune, let live = WindowServer.liveWindowIDs(), !live.isEmpty else { return }
        let before = store.count
        var trial = store
        trial.retainOnly(live)
        guard (before - trial.count) * 2 <= before else {
            logger.info("restore prune skipped: would drop \(before - trial.count)/\(before)")
            return
        }
        if trial.count != before { store = trial; persistStore() }
    }

    private func cancelAllVerifications() {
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
        pendingVerifications.removeValue(forKey: info.id)?.cancel()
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
                    logger.info("not a window drag: win=\(id) did not move")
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
        guard settings.linkedResize, let id = windowID, !isExcluded(pid: pid) else { return }
        let others = WindowServer.onScreenNormalWindows(excludingPID: ownPID).filter { $0.id != id }
        // Only neighbours on the dragged window's display.
        let region = Geometry.display(at: CGPoint(x: initialFrame.midX, y: initialFrame.midY), in: displays)?.frame
        let found = Neighbors.adjacent(to: initialFrame, candidates: others.map(\.bounds), gap: CGFloat(settings.gap),
                                       region: region)
        for (index, edge) in found {
            let w = others[index]
            guard !isExcluded(pid: w.pid) else { continue }
            let center = CGPoint(x: w.bounds.midX, y: w.bounds.midY)
            guard let axw = AXWindow.find(pid: w.pid, at: center, matching: w.bounds), axw.isResizable else { continue }
            if !linkedPIDsWithEnhancedUI.contains(w.pid), AXWindow.disableEnhancedUI(pid: w.pid) {
                linkedPIDsWithEnhancedUI.insert(w.pid)
            }
            links.append(Link(id: w.id, window: axw, initial: w.bounds, edge: edge, last: w.bounds))
        }
        resizing = !links.isEmpty
        if resizing {
            logger.info("linked resize win=\(id) neighbours=\(self.links.count)")
            startWatchdog()
            syncLinkedResize(time: time, force: true)
        }
    }

    private func syncLinkedResize(time: TimeInterval, force: Bool = false) {
        guard let id = windowID, force || time - lastBoundsQuery >= 0.016 else { return }
        lastBoundsQuery = time
        guard let a = WindowServer.info(id)?.bounds else { return }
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
        if let id = windowID, let a = WindowServer.info(id)?.bounds {
            changed = store.updateSnappedFrame(windowID: id, to: a) || changed
        }
        for l in links {
            if let f = l.window.frame { changed = store.updateSnappedFrame(windowID: l.id, to: f) || changed }
        }
        if changed { persistStore() }
        linkedPIDsWithEnhancedUI.forEach { AXWindow.enableEnhancedUI(pid: $0) }
        linkedPIDsWithEnhancedUI.removeAll()
        links.removeAll()
        resizing = false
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
        ax = AXWindow.find(pid: pid, at: cursor, matching: currentFrame)
        originalFrame = initialFrame

        guard let id = windowID else { return }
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
        if settings.restoreOnDrag, ax != nil {
            let before = store.count
            record = store.takeIfStillSnapped(windowID: id, currentFrame: currentFrame, ownerPID: Int32(pid))
            if store.count != before { persistStore() }
        }

        if let record {
            originalFrame = record.originalFrame
            if let ax {
                logger.info("restore: record win=\(id) from=\(Double(currentFrame.width))x\(Double(currentFrame.height)) to=\(Double(record.originalFrame.width))x\(Double(record.originalFrame.height))")
                applyRestore(ax: ax, id: id, currentFrame: currentFrame, size: record.originalFrame.size,
                             cursor: cursor, time: time)
                if dropRestore != nil { dropRecord = (id, record) }
            }
            return
        }

        // No (valid) record: window may be maximised / snapped by something else.
        guard settings.restoreOnDrag, let ax, ax.isResizable,
              let display = Geometry.display(at: CGPoint(x: initialFrame.midX, y: initialFrame.midY), in: displays)
                ?? Geometry.display(at: cursor, in: displays) else {
            logger.info("drag start win=\(id) ax=\(self.ax != nil)")
            return
        }
        let visible = display.visibleFrame
        guard SnapHeuristics.looksSnapped(initialFrame, visible: visible, gaps: [CGFloat(settings.gap), 0]),
              let size = SnapHeuristics.normalSize(current: currentFrame.size, visible: visible) else {
            logger.info("drag start win=\(id) ax=true no-restore")
            return
        }
        let target = RestorePlacement.frame(current: currentFrame, restoreSize: size, cursor: cursor, visible: visible)
        originalFrame = target
        logger.info("restore: fallback win=\(id) from=\(Double(currentFrame.width))x\(Double(currentFrame.height)) to=\(Double(size.width))x\(Double(size.height))")
        applyRestore(ax: ax, id: id, currentFrame: currentFrame, size: size, cursor: cursor, time: time)
    }

    private func applyRestore(ax: AXWindow, id: CGWindowID, currentFrame: CGRect, size: CGSize,
                              cursor: CGPoint, time: TimeInterval) {
        if let app = NSRunningApplication(processIdentifier: pid), defersRestore(app) {
            let ratio = currentFrame.width > 0 ? (cursor.x - currentFrame.minX) / currentFrame.width : 0.5
            dropRestore = (size, min(max(ratio, 0.05), 0.95), min(max(cursor.y - currentFrame.minY, 8), 40))
            logger.info("restore deferred to drop win=\(id)")
            return
        }
        let visible = (Geometry.display(at: cursor, in: displays)
            ?? Geometry.display(at: CGPoint(x: currentFrame.midX, y: currentFrame.midY), in: displays))?.visibleFrame
        let target = RestorePlacement.frame(current: currentFrame, restoreSize: size, cursor: cursor, visible: visible)
        ax.withEnhancedUIDisabled {
            ax.setSize(target.size)
            ax.setPosition(target.origin)
        }
        logger.info("restored win=\(id) to \(target.debugDescription, privacy: .private)")
        restoreToken += 1
        let token = restoreToken
        restoreFix = RestoreFix(grab: CGPoint(x: cursor.x - target.minX, y: cursor.y - target.minY), token: token,
                                before: currentFrame, cursor: cursor)
        // One-shot check, independent of mouse movement.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.verifyRestore(token: token)
        }
    }

    /// Some apps keep the old grab offset after the restore, so the window ends
    /// up away from the cursor. Check the real bounds once and re-place if needed.
    private func verifyRestore(token: Int) {
        guard let fix = restoreFix, fix.token == token, machine.isTracking,
              let id = windowID, let ax else { return }
        restoreFix = nil
        let p = lastPoint
        guard let b = WindowServer.info(id)?.bounds else { return }
        let dx = p.x - b.minX - fix.grab.x
        let dy = p.y - b.minY - fix.grab.y
        let outside = p.x < b.minX || p.x > b.maxX
        guard outside || abs(dx) > 8 || abs(dy) > 8 else { return }
        // The app keeps its own grab offset, so the smaller window would trail the cursor
        // for the whole drag. Give it back its old size (same offset, so it follows the
        // cursor) and apply the restore once at the drop instead.
        let ratio = fix.before.width > 0 ? min(max((fix.cursor.x - fix.before.minX) / fix.before.width, 0.05), 0.95) : 0.5
        let grabY = min(max(fix.cursor.y - fix.before.minY, 8), 40)
        let size = b.size
        ax.withEnhancedUIDisabled {
            ax.setSize(fix.before.size)
            ax.setPosition(CGPoint(x: (p.x - fix.before.width * ratio).rounded(), y: (p.y - (fix.cursor.y - fix.before.minY)).rounded()))
        }
        logger.info("restore offset: app keeps grab, restore deferred to drop win=\(id)")
        dropRestore = (size, ratio, grabY)
        // No automatic learning: a fast drag lags the cursor by a frame and would
        // wrongly blacklist healthy apps. Known offenders are listed above.
    }

    // MARK: watchdog (missed mouse-up)

    private func startWatchdog() {
        guard watchdog == nil else { return }
        watchdogMisses = 0
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.watchdogTick() }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    private func stopWatchdog() {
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

    private func logNearBottom(_ p: CGPoint) {
        guard let d = Geometry.display(at: p, in: displays) else { return }
        let dist = d.frame.maxY - p.y
        let near = dist <= detector.config.triggerDistance
        defer { wasNearBottom = near }
        guard near, !wasNearBottom else { return }    // once per entry, not per event
        logger.info("near bottom bottomEdgeSnaps=\(self.detector.config.bottomEdgeSnaps, privacy: .public)")
    }

    private func update(at p: CGPoint, useBar: Bool = true) {
        logNearBottom(p)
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
                logger.info("shared edge: waiting zone=\(det.zone.rawValue, privacy: .public) display=\(det.displayID)")
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.machine.isTracking else { return }
                    let again = self.detector.detect(point: self.lastPoint, velocity: .zero,
                                                     displays: self.displays, current: self.current)
                    // Still resting in the same display's shared band (possibly nearer a corner).
                    if let again, again.viaSharedEdge, again.displayID == det.displayID {
                        logger.info("shared edge: snap zone=\(again.zone.rawValue, privacy: .public)")
                        self.apply(again)
                    } else {
                        logger.info("shared edge: passed through")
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
        logger.info("zone -> \(det?.zone.rawValue ?? "none", privacy: .public)")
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
        if zone != nil { dropRecord = nil }   // a snap commit writes its own record
        if let zone, barTarget != nil, let barDisp {
            // Layout panel cell: never fall back to a zone frame (fill-remaining would widen it).
            let frame = lockedTarget ?? LayoutEngine.frame(unit: barTarget!, in: barDisp.visibleFrame, gap: CGFloat(settings.gap))
            commit(zone: zone, display: barDisp, target: frame,
                   bar: barLayoutAtDrop.map { (unit: barTarget!, layout: $0) })
        } else if let zone, let det, let display = displays.first(where: { $0.id == det.displayID }) {
            commit(zone: zone, display: display, target: lockedTarget, bar: nil)
        } else if let drop = dropRestore, let ax, let id = windowID {
            let pending = dropRecord
            dropRecord = nil
            // After the app has processed the mouse-up (some browsers end their drag loop with its
            // own offset), so the placement is not overwritten.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self else { return }
                // The same window may already be grabbed again; never resize it in the middle of a new drag,
                // and put its original size back on record so the next restore still has it.
                switch DeferredRestore.action(leftButtonDown: NSEvent.pressedMouseButtons & 1 != 0,
                                              hasPendingRecord: pending != nil,
                                              recordAlreadyStored: self.store.record(for: id) != nil) {
                case .apply:
                    self.applyDropRestore(drop, ax: ax, id: id, at: p)
                case .putRecordBack:
                    if let pending { self.store.recordSnap(windowID: pending.id, pending.record); self.persistStore() }
                case .nothing:
                    break
                }
            }
        }
        endGesture()
    }

    private func commit(zone: SnapZone, display: DisplayInfo, target explicitTarget: CGRect?,
                        bar: (unit: CGRect, layout: Int)?) {
        guard let id = windowID, Permissions.canControl(pid: pid) else { return }
        let target = explicitTarget ?? targetFrame(zone, on: display)
        let ownerPID = Int32(pid)
        let serverFrame = WindowServer.info(id)?.bounds ?? target
        guard let win = ax ?? AXWindow.find(pid: pid, at: lastPoint, matching: serverFrame) else {
            logger.error("commit failed: no AX window for win=\(id)")
            return
        }
        let beforeSnap = originalFrame ?? store.takeIfStillSnapped(windowID: id, currentFrame: initialFrame, ownerPID: ownerPID)?.originalFrame ?? initialFrame
        let achieved = place(win, id: id, target: target, zone: zone, display: display, before: beforeSnap)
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
                      onEnd: { [weak self, weak session] in if self?.assist === session { self?.assist = nil } }) { [weak self] candidate, cell, done in
            guard let self else { done(false); return }
            self.placeCandidate(candidate, target: cell.frame, zone: .anchorZone(forUnit: cell.unit),
                                display: display, completion: done)
        }
    }

    /// Unminimized/unhidden windows are not resolvable at once: retry briefly (6 x 0.15 s).
    private func placeCandidate(_ item: SwitchWindow, target: CGRect, zone: SnapZone, display: DisplayInfo,
                                attempt: Int = 0, completion: @escaping (Bool) -> Void) {
        func retry() {
            guard attempt < 6 else { completion(false); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.placeCandidate(item, target: target, zone: zone, display: display,
                                     attempt: attempt + 1, completion: completion)
            }
        }
        // Access may have changed since the picker opened. Never unhide a denied app.
        guard Permissions.canControl(pid: item.pid) else { completion(false); return }
        if attempt == 0, item.hidden { NSRunningApplication(processIdentifier: item.pid)?.unhide() }
        let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
        guard let element = item.element ?? AXWindow.find(pid: item.pid, at: point, matching: item.frame)?.element else { retry(); return }
        let win = AXWindow(element: element, pid: item.pid)
        if attempt == 0, item.minimized {
            guard AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success else { completion(false); return }
        }
        guard let frame = win.frame else { retry(); return }
        var id = item.id
        if id >= 0xF0000000 {
            let matches = WindowServer.onScreenNormalWindows(excludingPID: ownPID).filter {
                $0.pid == item.pid && Geometry.isNear($0.bounds, frame, tolerance: 2)
            }
            guard matches.count == 1 else { retry(); return }
            id = matches[0].id
        }
        guard WindowServer.info(id)?.pid == item.pid else { retry(); return }
        let before = store.takeIfStillSnapped(windowID: id, currentFrame: frame, ownerPID: item.pid)?.originalFrame ?? frame
        let achieved = place(win, id: id, target: target, zone: zone, display: display, before: before)
        SwitchWindowCatalog.activate(SwitchWindow(id: id, pid: item.pid, title: item.title, appName: item.appName,
            frame: achieved, minimized: false, hidden: false, otherSpace: item.otherSpace,
            zOrder: item.zOrder, element: element, icon: item.icon))
        completion(true)
    }

    @discardableResult
    private func place(_ win: AXWindow, id: CGWindowID, target: CGRect, zone: SnapZone,
                       display: DisplayInfo, before: CGRect) -> CGRect {
        pendingVerifications.removeValue(forKey: id)?.cancel()
        win.setFrame(target)
        let achieved = fixUp(win, target: target, zone: zone, visible: display.visibleFrame)
        let original = Geometry.ensureVisible(before, displays: displays)
        let ownerPID = win.pid
        store.recordSnap(windowID: id, SnapRecord(originalFrame: original, snappedFrame: achieved,
                                                 zone: zone, displayID: display.id, ownerPID: ownerPID))
        persistStore()
        logger.info("snapped win=\(id) zone=\(zone.rawValue, privacy: .public) target=\(target.debugDescription, privacy: .private) got=\(achieved.debugDescription, privacy: .private)")

        // Some apps apply geometry lazily (e.g. a maximized browser moved to another display re-maximizes
        // itself there a moment later). Verify twice; if the window drifted, set the whole frame again.
        scheduleVerification(win, id: id, target: target, zone: zone, display: display,
                             original: original, expected: achieved, delays: [0.12, 0.35])
        return achieved
    }

    private func scheduleVerification(_ win: AXWindow, id: CGWindowID, target: CGRect, zone: SnapZone,
                                      display: DisplayInfo, original: CGRect, expected: CGRect, delays: [TimeInterval]) {
        guard let delay = delays.first else { return }
        let ownerPID = win.pid
        let verification = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingVerifications.removeValue(forKey: id)
            guard !self.machine.isTracking, let f = win.frame else { return }   // user grabbed it again: leave it
            var now = expected
            // Compare with the target too: a window can report its old size right away (Chromium moved across
            // displays keeps its old bounds), so `expected` may already be the wrong frame.
            let sizeOff = abs(f.width - target.width) > 2 || abs(f.height - target.height) > 2
            if !Geometry.isNear(f, expected, tolerance: 2) || sizeOff {
                win.setFrame(target)
                now = self.fixUp(win, target: target, zone: zone, visible: display.visibleFrame)
                self.store.recordSnap(windowID: id, SnapRecord(originalFrame: original, snappedFrame: now,
                                                              zone: zone, displayID: display.id, ownerPID: ownerPID))
                self.persistStore()
            }
            self.scheduleVerification(win, id: id, target: target, zone: zone, display: display,
                                      original: original, expected: now, delays: Array(delays.dropFirst()))
        }
        pendingVerifications[id] = verification
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: verification)
    }

    /// Handles windows with a minimum size or fixed size: keep them attached
    /// to the zone's side instead of overflowing off-screen.
    @discardableResult
    private func fixUp(_ win: AXWindow, target: CGRect, zone: SnapZone, visible: CGRect) -> CGRect {
        guard let f = win.frame else { return target }
        if Geometry.isNear(f, target, tolerance: 1) { return f }
        let origin = LayoutEngine.anchoredOrigin(for: f.size, target: target, zone: zone, visible: visible)
        if origin != f.origin { win.setPosition(origin) }
        return win.frame ?? CGRect(origin: origin, size: f.size)
    }

    // MARK: keyboard tiling

    /// True when keyboard tiling may place windows of this app.
    func canPlaceFromKeyboard(pid: pid_t) -> Bool { isRunning && pid != ownPID && !isExcluded(pid: pid) }

    /// Places a window like a drop on the left/right edge. `pair` windows skip fill-remaining
    /// (they are placed as exact halves). Returns false when the window or display is unusable.
    @discardableResult
    func placeFromKeyboard(_ win: AXWindow, id: CGWindowID, zone: SnapZone, pair: Bool) -> Bool {
        guard isRunning, let frame = win.frame else { return false }
        if displays.isEmpty { displays = DisplayManager.displays() }
        guard let display = Geometry.display(at: CGPoint(x: frame.midX, y: frame.midY), in: displays) else { return false }
        let gap = CGFloat(settings.gap)
        var target = LayoutEngine.frame(for: zone, in: display.visibleFrame, gap: gap)
        if !pair, settings.fillRemaining, zone == .leftHalf || zone == .rightHalf {
            let others = WindowServer.onScreenNormalWindows(excludingPID: ownPID).filter { $0.id != id }.map(\.bounds)
            target = Neighbors.fillRemaining(zone: zone, visible: display.visibleFrame, gap: gap, others: others) ?? target
        }
        let before = store.takeIfStillSnapped(windowID: id, currentFrame: frame, ownerPID: win.pid)?.originalFrame ?? frame
        place(win, id: id, target: target, zone: zone, display: display, before: before)
        return true
    }

    private func cancelGesture() {
        guard machine.isTracking || machine.phase == .potentialDrag else { return }
        machine.cancel()
        hideSnapBar(immediately: true)
        cancelDwell()
        stopEdgeBarrier()
        endLinkedResize()
        stopWatchdog()
        restoreFix = nil
        restoreDropRecord()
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

    /// Esc / watchdog / no AX at drop: the window kept its snapped size, so keep its record too.
    private func restoreDropRecord() {
        guard let drop = dropRecord else { return }
        dropRecord = nil
        store.recordSnap(windowID: drop.id, drop.record)
        persistStore()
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
        logger.info("restored at drop win=\(id) to \(target.debugDescription, privacy: .private)")
    }

    private func endGesture() {
        restoreDropRecord()
        dropRestore = nil
        stopWatchdog()
        hideSnapBar(immediately: true)
        cancelDwell()
        stopEdgeBarrier()
        endLinkedResize()
        currentTarget = nil
        neighborFrames = nil
        restoreFix = nil
        wasNearBottom = false
        preview.hide(immediately: true)
        machine.reset()
        windowID = nil
        ax = nil
        current = nil
        originalFrame = nil
        velocity.reset()
    }
}
