import AppKit
import ApplicationServices
import QuartzCore
import TunlukCore

/// Beta: hold the middle button and move to scroll. A press without movement stays an ordinary middle click.
final class MiddleScrollController {
    private enum State { case idle, pending, scrolling, gliding }

    /// Marks the click Tunluk replays, so the tap lets it through.
    private static let ownEvent: Int64 = 0x54554E4C

    private let settings: Settings
    var onEnablementChanged: (() -> Void)?
    private var enabledBySettings: Bool
    private var wanted = false
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var invalidateDisplayLink: (() -> Void)?
    private var state = State.idle
    private var anchor = CGPoint.zero
    /// Copy of the consumed press, replayed if it turns out to be a plain click.
    private var pressed: CGEvent?
    /// The press was consumed, so its release must be too, even after a forced stop.
    private var swallowRelease = false
    /// The press stopped a glide, so releasing it in place must not click anything.
    private var silentPress = false
    private var velocity = CGPoint.zero
    private var remainder = CGPoint.zero
    private var cadence = MiddleScrollLogic.Cadence(fps: 120)
    private var lastTick: TimeInterval = 0
    private var pressedAt: TimeInterval = 0
    /// Seconds the pointer has stayed away on the same side; drives the speed-up.
    private var held: Double = 0
    private var heading: CGFloat = 0
    private var marker: NSPanel?
    private let markerView = MiddleScrollMarkerView()

    init(settings: Settings) {
        self.settings = settings
        enabledBySettings = settings.middleScrollEnabled && settings.enabled
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let enabled = self.settings.middleScrollEnabled && self.settings.enabled
            guard enabled != self.enabledBySettings else { return }
            self.enabledBySettings = enabled
            self.onEnablementChanged?()
        }
        // A release can get lost across sleep or a user switch.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.stop()
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            // A detached display may stop delivering frames before mouse-up.
            self?.stop()
        }
    }

    /// AppDelegate owns the single retry timer for launch, grants and settings changes.
    func sync(trusted: Bool) {
        enabledBySettings = settings.middleScrollEnabled && settings.enabled
        wanted = enabledBySettings && trusted && !OnboardingWindowController.shared.isNeeded
        if wanted { install() } else { remove() }
    }

    private var installed: Bool {
        port.map { CFMachPortIsValid($0) && CGEvent.tapIsEnabled(tap: $0) } ?? false
    }

    var isReady: Bool { !wanted || installed }

    private func install() {
        if installed { return }
        remove()
        let mask: CGEventMask = (1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<MiddleScrollController>.fromOpaque(userInfo).takeUnretainedValue()
            return owner.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let created = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: mask, callback: callback,
                                              userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            logger.error("middle scroll event tap failed")
            return
        }
        let loop = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        port = created
        source = loop
    }

    private func remove() {
        stop()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        port = nil
        source = nil
    }

    /// Returns true when the event must be consumed.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // The release may have been missed; never keep scrolling on our own.
            stop()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        // Any other click ends the scrolling and goes through untouched.
        if type == .leftMouseDown || type == .rightMouseDown {
            stop()
            return false
        }
        guard event.getIntegerValueField(.mouseEventButtonNumber) == 2,
              event.getIntegerValueField(.eventSourceUserData) != Self.ownEvent else { return false }
        // No lookups while the left button is down (a window drag may be going on).
        if type == .otherMouseDown && CGEventSource.buttonState(.combinedSessionState, button: .left) {
            stop()
            swallowRelease = false
            return false
        }

        switch type {
        case .otherMouseDown:
            // A press that only stops a glide must not click whatever is under the pointer.
            let stoppingGlide = state == .gliding
            stop()
            swallowRelease = false
            guard isAllowed(at: event.location) else {
                return false
            }
            swallowRelease = true
            silentPress = stoppingGlide
            state = .pending
            anchor = event.location
            pressed = event.copy()
            startFrames()
            return true
        case .otherMouseUp:
            guard swallowRelease else { return false }
            swallowRelease = false
            switch state {
            case .pending:
                // A quick flick can end before the timer saw it; that is not a click.
                let dx = event.location.x - anchor.x, dy = event.location.y - anchor.y
                if !silentPress && !MiddleScrollLogic.isDrag(dx: dx, dy: dy) { replayClick(release: event) }
                stop()
            case .scrolling:
                hideMarker()
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { stop() } else { state = .gliding }
            case .idle, .gliding:
                break
            }
            return true
        default:
            return false
        }
    }

    /// Allowed by default. Order: frontmost-window checks, user lists, built-in deny (cached per app), light AX veto.
    private func isAllowed(at point: CGPoint) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              !settings.excludedBundleIDs.contains(id), Permissions.canControl(app),
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        var frame: CGRect?
        for window in windows where window[kCGWindowLayer as String] as? Int == 0 {
            guard let raw = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw), bounds.contains(point) else { continue }
            guard window[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier else { return false }
            frame = bounds
            break
        }
        guard let frame else { return false }
        switch MiddleScrollPolicy.userVerdict(bundleID: id, always: settings.middleScrollApps, never: settings.middleScrollNeverApps) {
        case .allow: return true
        case .deny: return false
        case nil: break
        }
        let browser = isBrowser(id)
        if MiddleScrollPolicy.isHardDenied(bundleID: id, category: category(of: app), coversDisplay: coversDisplay(frame, at: point), isBrowser: browser) {
            return false
        }
        return axAllows(at: point, pid: app.processIdentifier, checkPDF: id == "com.brave.Browser")
    }

    private var browserCache: [String: Bool] = [:]
    private var categoryCache: [String: String] = [:]

    private func category(of app: NSRunningApplication) -> String? {
        guard let id = app.bundleIdentifier else { return nil }
        if let cached = categoryCache[id] { return cached.isEmpty ? nil : cached }
        let value = app.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String }
        categoryCache[id] = value ?? ""
        return value
    }

    private func coversDisplay(_ frame: CGRect, at point: CGPoint) -> Bool {
        var count: UInt32 = 0
        var display = CGDirectDisplayID()
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0 else { return false }
        return MiddleScrollPolicy.coversDisplay(window: frame, display: CGDisplayBounds(display))
    }

    /// Negative-only check: any error, timeout or missing tree allows. Runs at middle-down, capped at about 50 ms.
    private func axAllows(at point: CGPoint, pid: pid_t, checkPDF: Bool) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        // Chromium builds its web accessibility tree only on request; without it the PDF viewer can't be seen.
        if checkPDF, manualAccessibilityPIDs.insert(pid).inserted {
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, var element = hit else { return true }
        AXUIElementSetMessagingTimeout(element, 0.05)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.05
        var chain: [MiddleScrollPolicy.AXNode] = []
        var complete = false
        for _ in 0..<10 {
            guard ProcessInfo.processInfo.systemUptime < deadline,
                  let role = axString(element, kAXRoleAttribute) else { return true }
            // Brave shows PDFs in Chromium's built-in viewer, a web area loaded from this extension.
            let pdf = checkPDF && role == "AXWebArea" && (axURL(element)?.contains(Self.pdfViewerExtension) ?? false)
            chain.append(.init(role: role, subrole: axString(element, kAXSubroleAttribute) ?? "", pdfViewer: pdf))
            if role == "AXWindow" || role == "AXApplication" { complete = true; break }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
                  let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
            AXUIElementSetMessagingTimeout(element, 0.05)
        }
        return MiddleScrollPolicy.axVerdict(chain: chain, complete: complete) == .allow
    }

    private var manualAccessibilityPIDs = Set<pid_t>()
    private static let pdfViewerExtension = "mhjfbmdgcfjbbpaeojofohoefgiehjai"

    private func axURL(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value) == .success else { return nil }
        return (value as? URL)?.absoluteString ?? (value as? String)
    }

    private func axString(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func isBrowser(_ id: String) -> Bool {
        if let cached = browserCache[id] { return cached }
        // Only asks macOS which apps handle this scheme; there is no host, so nothing can be loaded.
        guard let web = URL(string: "https:") else { return false }
        let result = NSWorkspace.shared.urlsForApplications(toOpen: web).contains { Bundle(url: $0)?.bundleIdentifier == id }
        browserCache[id] = result
        return result
    }

    private func replayClick(release: CGEvent) {
        for event in [pressed, release.copy()].compactMap({ $0 }) {
            event.setIntegerValueField(.eventSourceUserData, value: Self.ownEvent)
            event.post(tap: .cghidEventTap)
        }
    }

    private func startFrames() {
        pressedAt = ProcessInfo.processInfo.systemUptime
        let screens = NSScreen.screens
        let point = NSPoint(x: anchor.x, y: (screens.first?.frame.height ?? 0) - anchor.y)
        if #available(macOS 14.0, *), let screen = screens.first(where: { $0.frame.contains(point) }) {
            lastTick = 0
            let link = screen.displayLink(target: self, selector: #selector(displayFrame(_:)))
            let fps = Float(max(60, screen.maximumFramesPerSecond))
            cadence = MiddleScrollLogic.Cadence(fps: Double(fps))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: fps, preferred: fps)
            invalidateDisplayLink = { link.invalidate() }
            link.add(to: .main, forMode: .common)
            return
        }

        cadence = MiddleScrollLogic.Cadence(fps: 120)
        lastTick = pressedAt
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            self?.tick(at: ProcessInfo.processInfo.systemUptime)
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @available(macOS 14.0, *)
    @objc private func displayFrame(_ link: CADisplayLink) {
        if lastTick == 0 { lastTick = link.timestamp }
        tick(at: link.targetTimestamp, interval: link.targetTimestamp - link.timestamp)
    }

    private func stop() {
        invalidateDisplayLink?()
        invalidateDisplayLink = nil
        timer?.invalidate()
        timer = nil
        state = .idle
        pressed = nil
        velocity = .zero
        remainder = .zero
        held = 0
        heading = 0
        hideMarker()
    }

    private func tick(at time: TimeInterval, interval: TimeInterval? = nil) {
        guard state != .idle, time > lastTick else { return }
        let dt = cadence.step(elapsed: time - lastTick, interval: interval)
        lastTick = time
        if ProcessInfo.processInfo.systemUptime - pressedAt > 120 { stop(); return }

        var target = CGPoint.zero
        if state != .gliding {
            guard let cursor = CGEvent(source: nil)?.location else { return }
            let dx = cursor.x - anchor.x, dy = cursor.y - anchor.y
            if state == .pending {
                guard MiddleScrollLogic.isDrag(dx: dx, dy: dy) else { return }
                state = .scrolling
                showMarker()
            }
            let side: CGFloat = abs(dy) > MiddleScrollLogic.deadZone ? (dy < 0 ? -1 : 1) : 0
            held = side != 0 && side == heading ? held + dt : 0
            heading = side
            markerView.direction = side
            let factor = CGFloat(settings.middleScrollSpeed)
            // Pointer below the start point reads further down the page (negative wheel delta).
            target = CGPoint(x: -factor * MiddleScrollLogic.speed(offset: dx), y: -factor * MiddleScrollLogic.speed(offset: dy, held: held))
        }

        let gliding = state == .gliding
        let dx = MiddleScrollLogic.advance(&velocity.x, target: target.x, dt: dt, gliding: gliding)
        let dy = MiddleScrollLogic.advance(&velocity.y, target: target.y, dt: dt, gliding: gliding)
        if gliding && hypot(velocity.x, velocity.y) < 8 { stop(); return }

        let y = MiddleScrollLogic.take(&remainder.y, adding: dy)
        let x = MiddleScrollLogic.take(&remainder.x, adding: dx)
        guard x != 0 || y != 0,
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: y, wheel2: x, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.post(tap: .cgSessionEventTap)
    }

    private func showMarker() {
        let size = MiddleScrollMarkerView.size
        // CG coordinates start at the top of the primary screen, AppKit at the bottom.
        let top = NSScreen.screens.first?.frame.height ?? 0
        let frame = NSRect(x: anchor.x - size / 2, y: top - anchor.y - size / 2, width: size, height: size)
        let panel = marker ?? NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        if marker == nil {
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .statusBar
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            markerView.frame = NSRect(origin: .zero, size: frame.size)
            panel.hasShadow = false
            panel.contentView = markerView
            marker = panel
        }
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    private func hideMarker() { marker?.orderOut(nil) }
}
