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
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, Float(cursor.x), Float(cursor.y), &hit) == .success, let hit {
            var hitPid: pid_t = 0
            AXUIElementGetPid(hit, &hitPid)
            if hitPid == pid, let w = windowOf(hit) {
                let candidate = AXWindow(element: w, pid: pid)
                if let f = candidate.frame, Geometry.isNear(f, frame, tolerance: 2) { return candidate }
            }
        }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        var best: (AXWindow, CGFloat)?
        for el in windows.prefix(12) {
            let w = AXWindow(element: el, pid: pid)
            // A nil frame means the app timed out / cannot complete: stop asking it.
            guard let f = w.frame else { break }
            guard Geometry.sizeNear(f.size, frame.size, tolerance: 2) else { continue }
            let score = abs(f.minX - frame.minX) + abs(f.minY - frame.minY)
            if score < (best?.1 ?? .infinity) { best = (w, score) }
        }
        guard let b = best, b.1 < 400 else { return nil }
        return b.0
    }

    private static func windowOf(_ el: AXUIElement) -> AXUIElement? {
        var role: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role) == .success,
           (role as? String) == (kAXWindowRole as String) { return el }
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &winRef) == .success,
              let win = winRef, CFGetTypeID(win) == AXUIElementGetTypeID() else { return nil }
        return (win as! AXUIElement)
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

    @discardableResult func setPosition(_ p: CGPoint) -> Bool {
        var v = p
        guard let value = AXValueCreate(.cgPoint, &v) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }

    @discardableResult func setSize(_ s: CGSize) -> Bool {
        var v = s
        guard let value = AXValueCreate(.cgSize, &v) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) == .success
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

    static func enableEnhancedUI(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    private func axValue(_ attr: String) -> AXValue? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &raw) == .success,
              let ref = raw, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return (ref as! AXValue)
    }

    private func copyPoint(_ attr: String) -> CGPoint? {
        guard let v = axValue(attr) else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v, .cgPoint, &p) ? p : nil
    }

    private func copySize(_ attr: String) -> CGSize? {
        guard let v = axValue(attr) else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v, .cgSize, &s) ? s : nil
    }
}
