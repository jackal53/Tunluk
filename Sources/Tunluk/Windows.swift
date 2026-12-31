import AppKit
import ApplicationServices
import TunlukCore

/// Window-server view of a window (public CGWindowList API, no Screen
/// Recording permission needed for id / pid / layer / bounds).
struct WindowInfo {
    let id: CGWindowID
    let pid: pid_t
    let layer: Int
    let bounds: CGRect   // global top-left coordinates

    init?(_ d: [String: Any]) {
        guard let id = (d[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let pid = (d[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let layer = (d[kCGWindowLayer as String] as? NSNumber)?.intValue,
              let bd = d[kCGWindowBounds as String] as? NSDictionary,
              let b = CGRect(dictionaryRepresentation: bd as CFDictionary) else { return nil }
        self.id = id; self.pid = pid; self.layer = layer; self.bounds = b
    }
}

enum WindowServer {
    static func info(_ id: CGWindowID) -> WindowInfo? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let first = list.first else { return nil }
        return WindowInfo(first)
    }

    /// Fallback when the mouse event carries no window number: topmost normal
    /// window under the point (list is front-to-back).
    static func topmostNormalWindow(at p: CGPoint) -> WindowInfo? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return nil }
        for d in list {
            guard let w = WindowInfo(d), w.bounds.contains(p) else { continue }
            if (d[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 0 { continue }
            return w.layer == 0 ? w : nil   // something non-normal is on top (menu, Dock…)
        }
        return nil
    }

    /// Visible normal windows, front-to-back, excluding Tunluk's own.
    static func onScreenNormalWindows(excludingPID own: pid_t) -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { d in
            guard let w = WindowInfo(d), w.layer == 0, w.pid != own,
                  (d[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0 else { return nil }
            return w
        }
    }

    /// nil when the window server query fails.
    static func liveWindowIDs() -> Set<UInt32>? {
        guard let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }
}

/// A single monotonic deadline across all synchronous requests in one lookup.
/// An AX call can still return late. Never start another one or use a late reply.
struct AXScanBudget {
    private let deadline: TimeInterval
    private let cap: Float
    private let now: () -> TimeInterval

    init(seconds: TimeInterval, cap: Float, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        self.deadline = now() + seconds
        self.cap = cap
    }

    // Zero resets AX to its default. Treat the final fraction of a millisecond
    // as expired both when issuing a request and when accepting its reply.
    private var availableTimeout: Float? {
        let remaining = min(TimeInterval(cap), deadline - now())
        guard !Task.isCancelled, remaining >= 0.001 else { return nil }
        return Float(remaining)
    }

    var expired: Bool { availableTimeout == nil }

    func request<T>(_ operation: (Float) -> T?) -> T? {
        guard let remaining = availableTimeout else { return nil }
        let result = operation(remaining)
        return expired ? nil : result
    }

    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        request { timeout in
            guard AXUIElementSetMessagingTimeout(element, timeout) == .success else { return nil }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value
        }
    }
}

/// Accessibility handle for another app's window. Every call can fail or be
/// slow (hung app), so callers always check results and a short messaging
/// timeout is set.
struct AXWindow {
    let element: AXUIElement
    let pid: pid_t

    static let timeout: Float = 0.25

    /// Prefer the element under the cursor (robust while the window moves),
    /// fall back to matching the app's windows against the server frame.
    static func find(pid: pid_t, at cursor: CGPoint, matching frame: CGRect) -> AXWindow? {
        let budget = AXScanBudget(seconds: 0.25, cap: timeout)
        // Setting a timeout on the system-wide object changes it for the entire process.
        let app = AXUIElementCreateApplication(pid)
        let hit: AXUIElement? = budget.request { remaining in
            guard AXUIElementSetMessagingTimeout(app, remaining) == .success else { return nil }
            var result: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(cursor.x), Float(cursor.y), &result) == .success
            else { return nil }
            return result
        }
        if let hit {
            var hitPid: pid_t = 0
            if AXUIElementGetPid(hit, &hitPid) == .success, hitPid == pid, let w = windowOf(hit, budget: budget) {
                let candidate = AXWindow(element: w, pid: pid)
                if let f = candidate.frame(using: budget), Geometry.isNear(f, frame, tolerance: 2) {
                    return candidate.preparedForUse()
                }
            }
        }

        guard let windows = budget.attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var best: (AXWindow, CGFloat)?
        for el in windows.prefix(12) {
            let w = AXWindow(element: el, pid: pid)
            // A nil frame means the app timed out / cannot complete: stop asking it.
            guard let f = w.frame(using: budget) else { return nil }
            guard Geometry.sizeNear(f.size, frame.size, tolerance: 2) else { continue }
            let score = abs(f.minX - frame.minX) + abs(f.minY - frame.minY)
            if score < (best?.1 ?? .infinity) { best = (w, score) }
        }
        guard !budget.expired, let b = best, b.1 < 400 else { return nil }
        return b.0.preparedForUse()
    }

    // A short final read must not shorten the timeout for subsequent placement.
    private func preparedForUse() -> AXWindow? {
        AXUIElementSetMessagingTimeout(element, Self.timeout) == .success ? self : nil
    }

    private static func windowOf(_ el: AXUIElement, budget: AXScanBudget) -> AXUIElement? {
        if (budget.attribute(el, kAXRoleAttribute) as? String) == (kAXWindowRole as String) { return el }
        guard let win = budget.attribute(el, kAXWindowAttribute), CFGetTypeID(win) == AXUIElementGetTypeID()
        else { return nil }
        return (win as! AXUIElement)
    }

    func frame(using budget: AXScanBudget) -> CGRect? {
        guard let p = copyPoint(kAXPositionAttribute, budget: budget),
              let s = copySize(kAXSizeAttribute, budget: budget) else { return nil }
        return CGRect(origin: p, size: s)
    }

    // MARK: geometry

    var position: CGPoint? { copyPoint(kAXPositionAttribute) }
    var size: CGSize? { copySize(kAXSizeAttribute) }
    var frame: CGRect? {
        guard let p = position, let s = size else { return nil }
        return CGRect(origin: p, size: s)
    }

    var isResizable: Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    @discardableResult func setPosition(_ p: CGPoint) -> Bool { writePosition(p) == .applied }

    @discardableResult func setSize(_ s: CGSize) -> Bool { writeSize(s) == .applied }

    func writePosition(_ p: CGPoint) -> WriteResult {
        var v = p
        guard let value = AXValueCreate(.cgPoint, &v) else { return .refused }
        return WriteResult(axCode: AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value).rawValue)
    }

    func writeSize(_ s: CGSize) -> WriteResult {
        var v = s
        guard let value = AXValueCreate(.cgSize, &v) else { return .refused }
        return WriteResult(axCode: AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value).rawValue)
    }

    /// Like `frame`, but says why there is none. Stops at the first failed read.
    func readFrame() -> (frame: CGRect?, result: WriteResult) {
        var origin = CGPoint.zero, size = CGSize.zero
        for (name, type) in [(kAXPositionAttribute, AXValueType.cgPoint), (kAXSizeAttribute, AXValueType.cgSize)] {
            var raw: CFTypeRef?
            let result = WriteResult(axCode: AXUIElementCopyAttributeValue(element, name as CFString, &raw).rawValue)
            guard result == .applied else { return (nil, result) }
            guard let ref = raw, CFGetTypeID(ref) == AXValueGetTypeID() else { return (nil, .refused) }
            let ok = type == .cgPoint ? AXValueGetValue(ref as! AXValue, type, &origin)
                : AXValueGetValue(ref as! AXValue, type, &size)
            guard ok else { return (nil, .refused) }
        }
        return (CGRect(origin: origin, size: size), .applied)
    }

    /// position → size → position: the first move lets the size fit on the
    /// target display, the last one fixes apps that re-anchor after resizing.
    func setFrame(_ r: CGRect) {
        withEnhancedUIDisabled {
            setPosition(r.origin)
            setSize(r.size)
            setPosition(r.origin)
        }
    }

    /// Some apps (with VoiceOver-style "enhanced UI" on) animate every AX
    /// resize, which feels laggy. Switch it off for the duration of a change.
    func withEnhancedUIDisabled(_ body: () -> Void) {
        let wasOn = AXWindow.disableEnhancedUI(pid: pid)
        body()
        if wasOn { AXWindow.enableEnhancedUI(pid: pid) }
    }

    /// Returns true if it was on (and is now switched off).
    static func disableEnhancedUI(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        let attr = "AXEnhancedUserInterface" as CFString
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, attr, &ref) == .success, (ref as? Bool) == true else { return false }
        AXUIElementSetAttributeValue(app, attr, kCFBooleanFalse)
        return true
    }

    @discardableResult static func enableEnhancedUI(pid: pid_t) -> WriteResult {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return WriteResult(axCode: AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString,
                                                               kCFBooleanTrue).rawValue)
    }

    /// For an app that stopped answering: restore off the main thread, and try again for a while.
    static func enableEnhancedUILater(pid: pid_t, delays: [TimeInterval] = [1, 2, 4, 8, 16]) {
        guard let delay = delays.first else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
            if enableEnhancedUI(pid: pid) == .unresponsive {
                enableEnhancedUILater(pid: pid, delays: Array(delays.dropFirst()))
            }
        }
    }

    private func axValue(_ attr: String, budget: AXScanBudget?) -> AXValue? {
        if let budget {
            guard let ref = budget.attribute(element, attr), CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
            return (ref as! AXValue)
        }
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &raw) == .success,
              let ref = raw, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return (ref as! AXValue)
    }

    private func copyPoint(_ attr: String, budget: AXScanBudget? = nil) -> CGPoint? {
        guard let v = axValue(attr, budget: budget) else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v, .cgPoint, &p) ? p : nil
    }

    private func copySize(_ attr: String, budget: AXScanBudget? = nil) -> CGSize? {
        guard let v = axValue(attr, budget: budget) else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v, .cgSize, &s) ? s : nil
    }
}
