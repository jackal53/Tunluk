import AppKit
import CoreGraphics
import TunlukCore

/// Sticky display edge: a CGEvent tap that exists ONLY while a window drag is running.
///
/// How the hold works: when the barrier starts holding, the cursor is warped ONCE to the seam point and
/// then detached from the mouse (`CGAssociateMouseAndMouseCursorPosition(0)`), so the real cursor, and
/// therefore the dragged window, stays at the seam. While detached the raw mouse deltas still arrive on the
/// events; they are fed to the barrier (push-through / back-off use real mouse travel) and the event location
/// is kept at the hold point.
///
/// Brake: in a short approach zone before the seam (slow drags only) the cursor is detached too and moved by
/// this tap (raw mouse delta, seam-normal part scaled down), so the hold is reached by slowing down instead of
/// a wall; after the hold the push-through also crosses by braked steps until the cursor is a few pt inside the
/// target display. Warping normally suppresses mouse events for ~0.25 s (a visible stall), so while the tap is
/// active the session's local-events suppression interval is set to 0 and restored afterwards. Every other path (release, back-off, stop, tap disabled, mouse up seen by the
/// safety timer, app termination) re-associates; `setDetached` is idempotent and `restoreAssociation()` is
/// safe to call from anywhere. Fast drags never hold, so they are never touched.
///
/// Cost: the callback is pure math (no AX, no window-server queries); hold/release changes are sent to
/// the main queue. Permission: same Accessibility grant as the other taps; if the tap cannot be
/// created, `start` returns false and the drag behaves exactly as without the feature.
final class EdgeTap {
    /// Called on the main queue when the barrier starts holding (true) or opens/ends (false), with the cursor point.
    var onChange: ((Bool, CGPoint) -> Void)?

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var barrier = EdgeBarrier()
    private var velocity = VelocityTracker()
    private var wasHolding = false
    private var disableCount = 0
    private var gaveUp = false
    private var safetyTimer: Timer?
    /// Process-wide: true while the cursor is detached from the mouse by this feature. Main thread only
    /// (the tap runs on the main run loop).
    private static var detached = false
    /// Local-events suppression (public CGEventSource API): zeroed while the tap is active, previous value restored after.
    private static var suppressionSource: CGEventSource?
    private static var savedSuppression: CFTimeInterval = 0
    /// Raw (unbraked) mouse position while the barrier moves the cursor itself; feeds the speed gate.
    private var rawPoint = CGPoint.zero
    /// Cursor point while braking (approach or crossing).
    private(set) var brakePoint: CGPoint?
    /// Where the cursor is being held or braked right now (mouse-up must judge/drop at this point).
    var controlledPoint: CGPoint? { holdPoint ?? brakePoint }

    private static func disableSuppression() {
        guard suppressionSource == nil, let src = CGEventSource(stateID: .combinedSessionState) else { return }
        savedSuppression = src.localEventsSuppressionInterval
        src.localEventsSuppressionInterval = 0
        suppressionSource = src
    }

    private static func restoreSuppression() {
        guard let src = suppressionSource else { return }
        src.localEventsSuppressionInterval = savedSuppression
        suppressionSource = nil
    }

    /// Current hold point while the barrier holds (valid synchronously, unlike `onChange`).
    private(set) var holdPoint: CGPoint?
    var isHolding: Bool { holdPoint != nil }

    /// Idempotent. Always safe to call; guarantees the cursor follows the mouse again.
    static func restoreAssociation() {
        restoreSuppression()
        guard detached else { return }
        detached = false
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private func setDetached(_ on: Bool) {
        if on {
            guard !Self.detached else { return }
            Self.detached = true
            CGAssociateMouseAndMouseCursorPosition(0)
            safetyTimer?.invalidate()
            // Safety net: if the button is up (mouse-up missed, drag cancelled elsewhere), never stay detached.
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self?.releaseHold()
            }
            RunLoop.main.add(t, forMode: .common)   // fire during menu tracking too
            safetyTimer = t
        } else {
            safetyTimer?.invalidate()
            safetyTimer = nil
            Self.restoreAssociation()
        }
    }

    /// Ends any hold and re-associates; the cursor stays where it is.
    private func releaseHold() {
        let was = holdPoint
        holdPoint = nil
        brakePoint = nil
        setDetached(false)
        barrier.reset()
        if let was { publish(false, was) }
    }

    var isActive: Bool { port != nil && !gaveUp }

    @discardableResult
    func start(displays: [DisplayInfo]) -> Bool {
        stop()
        guard displays.count > 1 else { return false }
        barrier.setDisplays(displays)
        velocity.reset()
        wasHolding = false
        disableCount = 0
        gaveUp = false
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<EdgeTap>.fromOpaque(userInfo).takeUnretainedValue()
            owner.handle(type, event)
            return Unmanaged.passUnretained(event)
        }
        guard let created = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: 1 << CGEventType.leftMouseDragged.rawValue,
                                              callback: callback,
                                              userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            logger.info("edge barrier: tap unavailable, feature off for this drag")
            return false
        }
        let loop = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        Self.disableSuppression()
        port = created
        source = loop
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        port = nil
        source = nil
        barrier.reset()
        holdPoint = nil
        brakePoint = nil
        wasHolding = false
        setDetached(false)
        Self.restoreSuppression()
    }

    deinit { stop() }   // the tap holds an unretained pointer to self

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            disableCount += 1
            let at = holdPoint ?? event.location
            holdPoint = nil
            brakePoint = nil
            setDetached(false)
            barrier.reset()
            publish(false, at)
            if disableCount >= 3 {
                // Keeps failing: give up for this drag, behave as without the feature.
                gaveUp = true
                logger.info("edge barrier: tap keeps being disabled, giving up for this drag")
            } else if let port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return
        }
        guard type == .leftMouseDragged, !gaveUp else { return }
        let p = event.location
        let time = ProcessInfo.processInfo.systemUptime   // CGEvent timestamps are mach ticks, not ns
        let delta = CGVector(dx: event.getDoubleValueField(.mouseEventDeltaX),
                             dy: event.getDoubleValueField(.mouseEventDeltaY))
        // While braking the event location is our own point, so judge speed by the raw mouse travel.
        if brakePoint != nil { rawPoint = CGPoint(x: rawPoint.x + delta.dx, y: rawPoint.y + delta.dy) } else { rawPoint = p }
        velocity.add(rawPoint, at: time)
        let v = velocity.velocity
        switch barrier.feed(point: p, delta: delta, time: time, speed: hypot(v.dx, v.dy)) {
        case .pass:
            // Backed off / slid off the seam (or never held): the cursor follows the mouse again from here.
            let wasHeld = holdPoint != nil
            holdPoint = nil
            brakePoint = nil
            setDetached(false)
            if wasHolding || wasHeld { velocity.reset() }   // don't let a stale sample skip the next hold
            publish(false, p)
        case .hold(let point):
            if holdPoint == nil {
                CGWarpMouseCursorPosition(point)   // once: put the real cursor (and the dragged window) at the seam
                setDetached(true)
            }
            brakePoint = nil
            holdPoint = point
            event.location = point
            event.setDoubleValueField(.mouseEventDeltaX, value: 0)
            event.setDoubleValueField(.mouseEventDeltaY, value: 0)
            publish(true, point)
        case .brake(let point):
            // Approach zone / gradual crossing: the cursor is ours; follow the braked point.
            let from = brakePoint ?? p
            holdPoint = nil
            CGWarpMouseCursorPosition(point)
            setDetached(true)
            brakePoint = point
            event.location = point
            event.setDoubleValueField(.mouseEventDeltaX, value: point.x - from.x)
            event.setDoubleValueField(.mouseEventDeltaY, value: point.y - from.y)
            publish(false, point)
        case .release(let point):
            // Push-through done / braking ended: place the cursor, then let the mouse drive again.
            holdPoint = nil
            brakePoint = nil
            CGWarpMouseCursorPosition(point)
            setDetached(false)
            event.location = point
            velocity.reset()
            publish(false, point)
        }
    }

    /// Only state changes reach the main queue (not every event).
    private func publish(_ holding: Bool, _ point: CGPoint) {
        guard holding != wasHolding else { return }
        wasHolding = holding
        DispatchQueue.main.async { [weak self] in self?.onChange?(holding, point) }
    }
}
