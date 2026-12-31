import AppKit
import ApplicationServices
import TunlukCore

/// Takes over macOS's Fn+Control+arrow tiling shortcuts so keyboard tiling uses Tunluk's
/// placement engine and gap. The tap lives only while Tunluk runs; quitting hands the keys back.
final class KeyboardTilingController {
    private let settings: Settings
    private let drag: DragController
    private var command = 0
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var swallowedKeyDown: Set<Int64> = []
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    /// Accessibility was found revoked while the tap was running.
    var onRevoked: (() -> Void)?

    init(settings: Settings, drag: DragController) {
        self.settings = settings
        self.drag = drag
    }

    var isInstalled: Bool { port.map { CFMachPortIsValid($0) && CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func start() {
        if isInstalled { return }
        remove()
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<KeyboardTilingController>.fromOpaque(userInfo).takeUnretainedValue()
            return owner.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        let candidates: [(CGEventTapLocation, String)] = [(.cghidEventTap, "hid"), (.cgSessionEventTap, "session"),
                                                          (.cgAnnotatedSessionEventTap, "annotatedSession")]
        for (location, name) in candidates {
            if let created = CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: .defaultTap,
                                               eventsOfInterest: mask, callback: callback,
                                               userInfo: Unmanaged.passUnretained(self).toOpaque()) {
                let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
                CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
                CGEvent.tapEnable(tap: created, enable: true)
                port = created
                source = runLoopSource
                if isInstalled {
                    logger.info("keyboard tiling event tap created location=\(name)")
                    return
                }
                remove()
            }
        }
        logger.error("keyboard tiling event tap failed (Accessibility permission missing?)")
    }

    func stop() { remove() }

    private func remove() {
        command &+= 1
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        port = nil; source = nil; swallowedKeyDown.removeAll()
    }

    /// Returns true when the event must be consumed. Only check trust for matching shortcuts, never query windows in the tap.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            swallowedKeyDown.removeAll()
            if InputTapPolicy.mayReenable(trusted: Permissions.isTrusted) {
                if let port { CGEvent.tapEnable(tap: port, enable: true) }
            } else {
                remove()
                DispatchQueue.main.async { [weak self] in self?.onRevoked?() }
            }
            return false
        case .keyDown:
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            let f = event.flags
            guard let action = KeyboardTiling.action(keyCode: key, control: f.contains(.maskControl),
                                                     shift: f.contains(.maskShift), command: f.contains(.maskCommand),
                                                     option: f.contains(.maskAlternate)) else { return false }
            guard settings.enabled, settings.keyboardTiling, !Permissions.scopeUnavailable,
                  let app = NSWorkspace.shared.frontmostApplication,
                  drag.canPlaceFromKeyboard(pid: app.processIdentifier), Permissions.canControl(app) else { return false }
            swallowedKeyDown.insert(key)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                let pid = app.processIdentifier
                command &+= 1
                let token = command
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.command == token, self.settings.keyboardTiling,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                    self.perform(action, pid: pid)
                }
            }
            return true
        case .keyUp:
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            return swallowedKeyDown.remove(key) != nil
        default:
            return false
        }
    }

    // MARK: placement (main thread)

    private func perform(_ action: KeyboardTilingAction, pid: pid_t) {
        let left: Bool, pair: Bool
        switch action {
        case .left: left = true; pair = false
        case .right: left = false; pair = false
        case .pairLeft: left = true; pair = true
        case .pairRight: left = false; pair = true
        }
        let token = command
        placeFocusedWindow(pid: pid, zone: left ? .leftHalf : .rightHalf, pair: pair) { [weak self] placed in
            guard pair, let self, self.command == token, self.settings.keyboardTiling,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let current = self.focusedWindow(pid: pid), CFEqual(current.element, placed.element),
                  self.windowID(of: current) == placed.id else { return }
            self.placePartner(for: placed, left: left)
        }
    }

    private func placePartner(for placed: PlacedWindow, left: Bool) {
        // Next window behind the focused one on the same display (list is front-to-back).
        let display = placed.display
        let displays = placed.screens
        let candidates = WindowServer.onScreenNormalWindows(excludingPID: ownPID).filter { w in
            w.id != placed.id && w.bounds.width >= 100 && w.bounds.height >= 100
                && Geometry.display(at: CGPoint(x: w.bounds.midX, y: w.bounds.midY), in: displays)?.id == display.id
        }
        for w in candidates {
            guard canPlace(pid: w.pid),
                  let ax = AXWindow.find(pid: w.pid, at: CGPoint(x: w.bounds.midX, y: w.bounds.midY), matching: w.bounds),
                  !CFEqual(ax.element, placed.element),
                  windowID(of: ax) == w.id
            else { continue }
            if drag.placeFromKeyboard(ax, id: w.id, zone: left ? .rightHalf : .leftHalf,
                                      pair: true, display: display) { return }
        }
    }

    /// Shared placement path: the keyboard shortcuts and the status-bar menu both put the app's
    /// focused window into a zone through the drag engine (Tunluk's gap, restore bookkeeping).
    struct PlacedWindow {
        let id: CGWindowID
        let element: AXUIElement
        let display: DisplayInfo
        let screens: [DisplayInfo]
    }

    @discardableResult
    func placeFocusedWindow(pid: pid_t, zone: SnapZone, pair: Bool = false,
                            onVerified: @escaping (PlacedWindow) -> Void = { _ in }) -> PlacedWindow? {
        guard drag.canPlaceFromKeyboard(pid: pid), Permissions.canControl(pid: pid),
              let focused = focusedWindow(pid: pid), let focusedID = windowID(of: focused),
              let frame = focused.frame else { return nil }
        let screens = DisplayManager.displays()
        guard let display = Geometry.display(at: CGPoint(x: frame.midX, y: frame.midY), in: screens) else { return nil }
        drag.beginKeyboardPlacement(screens: screens)
        let placed = PlacedWindow(id: focusedID, element: focused.element, display: display, screens: screens)
        guard drag.placeFromKeyboard(focused, id: focusedID, zone: zone, pair: pair,
                                     display: display, onVerified: { onVerified(placed) }) else { return nil }
        return placed
    }

    /// Check the target permission without querying its windows.
    func canPlace(pid: pid_t) -> Bool {
        drag.canPlaceFromKeyboard(pid: pid) && Permissions.canControl(pid: pid)
    }

    private func focusedWindow(pid: pid_t) -> AXWindow? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXWindow.timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        guard AXUIElementSetMessagingTimeout(element, AXWindow.timeout) == .success else { return nil }
        var fs: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &fs) == .success,
           (fs as? Bool) == true { return nil }
        return AXWindow(element: element, pid: pid)
    }

    private func windowID(of win: AXWindow) -> CGWindowID? {
        guard let frame = win.frame else { return nil }
        let matches = WindowServer.onScreenNormalWindows(excludingPID: ownPID)
            .filter { $0.pid == win.pid && Geometry.isNear($0.bounds, frame, tolerance: 2) }
        return matches.count == 1 ? matches.first?.id : nil
    }
}
