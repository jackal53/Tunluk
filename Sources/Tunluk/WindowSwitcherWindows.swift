import TunlukFront
import AppKit
import ApplicationServices
import TunlukCore

struct SwitchWindow {
    let id: CGWindowID
    let pid: pid_t
    let title: String
    let appName: String
    let frame: CGRect
    let minimized: Bool
    let hidden: Bool
    let otherSpace: Bool
    let zOrder: Int?
    let element: AXUIElement?
    let icon: NSImage?
}

enum SwitchWindowCatalog {
    private static var catalogApplications: [NSRunningApplication] {
        let apps = NSWorkspace.shared.runningApplications
        #if tunluk_dev
        if let target = Bench.target, !apps.contains(target) { return apps + [target] }
        #endif
        return apps
    }

    private static func eligible(_ app: NSRunningApplication) -> Bool {
        #if tunluk_dev
        if app.processIdentifier == Bench.target?.processIdentifier { return true }
        #endif
        return app.activationPolicy == .regular
    }

    private static func ownTitledWindow(_ item: [String: Any], ownPID: pid_t,
                                        onScreenIDs: Set<CGWindowID>) -> (WindowInfo, String)? {
        guard let info = WindowInfo(item), info.pid == ownPID, info.layer == 0,
              onScreenIDs.contains(info.id), info.bounds.width >= 200, info.bounds.height >= 100,
              let title = item[kCGWindowName as String] as? String, !title.isEmpty else { return nil }
        return (info, title)
    }

    private static func frameMatches(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) + abs(lhs.minY - rhs.minY)
            + abs(lhs.width - rhs.width) + abs(lhs.height - rhs.height) < 60
    }

    static func visibleOnly() -> [SwitchWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                             kCGNullWindowID) as? [[String: Any]] ?? []
        let apps = Dictionary(catalogApplications
            .filter { eligible($0) && $0.processIdentifier > 0 && $0.processIdentifier != ownPID }
            .map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let onScreenIDs = Set(raw.compactMap { WindowInfo($0)?.id })
        var windows = raw.enumerated().compactMap { index, item -> SwitchWindow? in
            guard let info = WindowInfo(item), info.pid != ownPID, info.layer == 0,
                  info.bounds.width >= 80, info.bounds.height >= 60,
                  (item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let app = apps[info.pid] else { return nil }
            return SwitchWindow(id: info.id, pid: info.pid,
                                title: (item[kCGWindowName as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
                                    ?? app.localizedName ?? L("Window", "Pencere"),
                                appName: app.localizedName ?? L("App", "Uygulama"), frame: info.bounds,
                                minimized: false, hidden: app.isHidden, otherSpace: false, zOrder: index,
                                element: nil, icon: app.icon)
        }
        for (index, item) in raw.enumerated() {
            guard let (info, title) = ownTitledWindow(item, ownPID: ownPID, onScreenIDs: onScreenIDs) else { continue }
            windows.append(SwitchWindow(id: info.id, pid: ownPID, title: title, appName: "Tunluk",
                                        frame: info.bounds, minimized: false, hidden: false, otherSpace: false,
                                        zOrder: index, element: nil, icon: NSRunningApplication.current.icon))
        }
        return applyFilters(windows)
    }

    /// User filters from Settings (thread-safe: UserDefaults + CG display lookup only).
    static func applyFilters(_ list: [SwitchWindow]) -> [SwitchWindow] {
        let s = Settings.shared
        var mouseDisplay: CGDirectDisplayID?
        if s.switcherScreens == .mouseScreen, let mouse = CGEvent(source: nil)?.location {
            var display: CGDirectDisplayID = 0
            var count: UInt32 = 0
            if CGGetDisplaysWithPoint(mouse, 1, &display, &count) == .success, count > 0 { mouseDisplay = display }
        }
        return list.filter { w in
            if w.minimized && !s.switcherShowMinimized { return false }
            if w.hidden && !s.switcherShowHidden { return false }
            if w.otherSpace && !s.switcherShowOtherSpaces { return false }
            if let mouseDisplay, !w.minimized, !w.otherSpace {
                var display: CGDirectDisplayID = 0
                var count: UInt32 = 0
                let center = CGPoint(x: w.frame.midX, y: w.frame.midY)
                if CGGetDisplaysWithPoint(center, 1, &display, &count) == .success, count > 0,
                   display != mouseDisplay { return false }
            }
            return true
        }
    }

    /// Called only when the switcher opens, on a background queue.
    static func collect(forAssist: Bool = false) -> [SwitchWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                             kCGNullWindowID) as? [[String: Any]] ?? []
        let visible = raw.enumerated().compactMap { index, item -> (WindowInfo, Int, String)? in
            guard let info = WindowInfo(item), info.pid != ownPID, info.layer == 0,
                  info.bounds.width >= 80, info.bounds.height >= 60,
                  (item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0 else { return nil }
            return (info, index, item[kCGWindowName as String] as? String ?? "")
        }
        if Task.isCancelled { return [] }
        let onScreenIDs = Set((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { WindowInfo($0)?.id })
        let apps = catalogApplications.filter {
            eligible($0) && $0.processIdentifier > 0 && $0.processIdentifier != ownPID
        }
        let appByPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [SwitchWindow] = []
        var usedIDs = Set<CGWindowID>()
        // Under the AX time budget, ask the apps with front-most on-screen windows first so a
        // slow app can only drop the least relevant entries (CG entries are still added below).
        var frontRank: [pid_t: Int] = [:]
        for (info, index, _) in visible where onScreenIDs.contains(info.id) {
            frontRank[info.pid] = min(frontRank[info.pid] ?? .max, index)
        }
        let prioritized = apps.sorted { (frontRank[$0.processIdentifier] ?? .max) < (frontRank[$1.processIdentifier] ?? .max) }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.4
        // Apps whose AX window list was read completely: AX already lists every real window
        // of theirs on the current Space, so extra on-screen CG windows are helper surfaces
        // (fullscreen toolbars, bubbles, popups) and must not become cards.
        var axCompletePIDs = Set<pid_t>()
        var axCardFrames: [pid_t: [CGRect]] = [:]
        var axNonStandardFrames: [pid_t: [CGRect]] = [:]
        for app in prioritized {
            if Task.isCancelled { return [] }
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
            let pid = app.processIdentifier
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.15)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else { continue }
            var complete = true
            defer { if complete { axCompletePIDs.insert(pid) } }
            for element in windows {
                if Task.isCancelled { return [] }
                if ProcessInfo.processInfo.systemUptime >= deadline { complete = false; break }
                AXUIElementSetMessagingTimeout(element, 0.15)
                var role: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
                      let roleName = role as? String else { complete = false; continue }
                guard roleName == (kAXWindowRole as String) else { continue }
                var subrole: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success,
                      let subroleName = subrole as? String else { complete = false; continue }
                let ax = AXWindow(element: element, pid: pid)
                guard let frame = ax.frame else { complete = false; continue }
                if subroleName != (kAXStandardWindowSubrole as String) && subroleName != "AXDialog" {
                    axNonStandardFrames[pid, default: []].append(frame)
                    continue
                }
                guard frame.width >= 80, frame.height >= 60 else { continue }
                axCardFrames[pid, default: []].append(frame)
                var titleValue: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleValue)
                let title = (titleValue as? String) ?? ""
                var minValue: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minValue)
                let minimized = (minValue as? Bool) ?? false
                // Prefer on-screen CG windows: off-screen helpers of the same app often share the
                // frame and would otherwise make the match ambiguous (duplicate cards).
                let allCandidates = visible.filter { $0.0.pid == pid && !usedIDs.contains($0.0.id) }
                let onScreenCandidates = allCandidates.filter { onScreenIDs.contains($0.0.id) }
                let candidates = onScreenCandidates.contains(where: { c in
                    let cg = c.0.bounds
                    return abs(cg.minX - frame.minX) + abs(cg.minY - frame.minY)
                        + abs(cg.width - frame.width) + abs(cg.height - frame.height) < 60
                }) ? onScreenCandidates : allCandidates
                let match = candidates.map { candidate -> ((WindowInfo, Int, String), CGFloat) in
                    let cg = candidate.0.bounds
                    var score = abs(cg.minX - frame.minX) + abs(cg.minY - frame.minY)
                        + abs(cg.width - frame.width) + abs(cg.height - frame.height)
                    if !title.isEmpty && !candidate.2.isEmpty && title != candidate.2 { score += 50 }
                    return (candidate, score)
                }.min { $0.1 < $1.1 }
                let matched = (match?.1 ?? .infinity) < 60 &&
                    candidates.filter({ candidate in
                        let cg = candidate.0.bounds
                        let distance = abs(cg.minX - frame.minX) + abs(cg.minY - frame.minY)
                            + abs(cg.width - frame.width) + abs(cg.height - frame.height)
                            + (!title.isEmpty && !candidate.2.isEmpty && title != candidate.2 ? 50 : 0)
                        return abs(distance - (match?.1 ?? .infinity)) < 1
                    }).count == 1 ? match?.0 : nil
                if let matched { usedIDs.insert(matched.0.id) }
                // AX exposes no public window ID; unmatched windows get a
                // temporary unique key. They cannot have a screenshot cache.
                let id = matched?.0.id ?? (0xF0000000 | CGWindowID(result.count + 1))
                result.append(SwitchWindow(id: id, pid: pid,
                                           title: title.isEmpty ? (app.localizedName ?? L("Window", "Pencere")) : title,
                                           appName: app.localizedName ?? L("App", "Uygulama"), frame: frame,
                                           minimized: minimized, hidden: app.isHidden,
                                           otherSpace: !minimized && !app.isHidden && matched != nil && !onScreenIDs.contains(id),
                                           zOrder: onScreenIDs.contains(id) ? matched?.1 : nil,
                                           element: element, icon: app.icon))
            }
        }
        // .optionAll can expose windows from other Spaces even when kAXWindowsAttribute does not.
        func key(_ pid: pid_t, _ title: String, _ f: CGRect) -> String {
            WindowSwitchLogic.dedupeKey(pid: pid, title: title, x: f.minX, y: f.minY, width: f.width, height: f.height)
        }
        var seen = Set(result.map { key($0.pid, $0.title, $0.frame) })
        for (info, index, title) in visible where !usedIDs.contains(info.id) {
            guard let app = appByPID[info.pid] else { continue }
            if axNonStandardFrames[info.pid]?.contains(where: { frameMatches($0, info.bounds) }) == true {
                usedIDs.insert(info.id)
                continue
            }
            let onScreen = onScreenIDs.contains(info.id)
            if !onScreen {
                guard WindowSwitchLogic.isOtherSpaceCandidate(
                    layer: info.layer, isOnScreen: false, title: title,
                    width: Double(info.bounds.width), height: Double(info.bounds.height),
                    alpha: 1, appHidden: app.isHidden) else { continue }
                // A display with a single Space cannot hide a window "on another desktop":
                // such off-screen windows are app-internal ghosts (seen in some multi-process apps).
                if SpacesInfo.singleSpace(at: CGPoint(x: info.bounds.midX, y: info.bounds.midY)) { continue }
            }
            let shownTitle = title.isEmpty ? (app.localizedName ?? L("Window", "Pencere")) : title
            // An AX window that stayed unmatched may be this very window: merge instead of duplicating.
            if onScreen, let i = result.firstIndex(where: { w in
                w.pid == info.pid && w.id >= 0xF0000000 && !w.minimized
                    && abs(w.frame.minX - info.bounds.minX) + abs(w.frame.minY - info.bounds.minY)
                    + abs(w.frame.width - info.bounds.width) + abs(w.frame.height - info.bounds.height) < 60
            }) {
                let w = result[i]
                result[i] = SwitchWindow(id: info.id, pid: w.pid, title: w.title, appName: w.appName, frame: w.frame,
                                         minimized: false, hidden: w.hidden, otherSpace: false, zOrder: index,
                                         element: w.element, icon: w.icon)
                continue
            }
            if onScreen && axCompletePIDs.contains(info.pid) {
                // A complete AX list identifies every real on-screen window; any CG-only
                // surface without a matching AX frame is an app helper, not a card.
                if axCardFrames[info.pid]?.contains(where: { frameMatches($0, info.bounds) }) == true {
                    usedIDs.insert(info.id)
                }
                continue
            }
            guard seen.insert(key(info.pid, shownTitle, info.bounds)).inserted else { continue }
            result.append(SwitchWindow(id: info.id, pid: info.pid, title: shownTitle,
                                       appName: app.localizedName ?? L("App", "Uygulama"), frame: info.bounds,
                                       minimized: false, hidden: app.isHidden,
                                       otherSpace: !onScreen,
                                       zOrder: onScreen ? index : nil,
                                       element: nil, icon: app.icon))
        }
        if forAssist { return result }
        // Tunluk's own titled windows (Settings): not reachable through AX from our own
        // process without risking a self-deadlock, so take them straight from the CG list.
        for (index, item) in raw.enumerated() {
            guard let (info, title) = ownTitledWindow(item, ownPID: ownPID, onScreenIDs: onScreenIDs) else { continue }
            result.append(SwitchWindow(id: info.id, pid: ownPID, title: title, appName: "Tunluk",
                                       frame: info.bounds, minimized: false, hidden: false, otherSpace: false,
                                       zOrder: index, element: nil, icon: NSRunningApplication.current.icon))
        }
        return applyFilters(result)
    }

    static func focusedWindowFrame(of pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let element = value, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        let window = AXWindow(element: element as! AXUIElement, pid: pid)
        return window.frame
    }

    static func activate(_ window: SwitchWindow) {
        if window.pid == ProcessInfo.processInfo.processIdentifier {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first { $0.windowNumber == Int(window.id) }?.makeKeyAndOrderFront(nil)
            }
            return
        }
        if window.hidden { _ = NSRunningApplication(processIdentifier: window.pid)?.unhide() }
        let point = CGPoint(x: window.frame.midX, y: window.frame.midY)
        let element = window.element ?? AXWindow.find(pid: window.pid, at: point, matching: window.frame)?.element
        if let element {
            AXUIElementSetMessagingTimeout(element, 0.15)
            // A dead/closed window: skip the rest instead of paying every timeout.
            var probe: CFTypeRef?
            let state = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &probe)
            if state == .cannotComplete || state == .notImplemented {
                // Hung / non-AX app: do not stack five more timeouts on the activation queue.
                NSRunningApplication(processIdentifier: window.pid)?.activate()
                return
            }
            if state == .invalidUIElement {
                // Cached element died (window re-created): look it up again by frame.
                let point = CGPoint(x: window.frame.midX, y: window.frame.midY)
                if let fresh = AXWindow.find(pid: window.pid, at: point, matching: window.frame)?.element,
                   !CFEqual(fresh, element) {
                    activate(SwitchWindow(id: window.id, pid: window.pid, title: window.title, appName: window.appName,
                                          frame: window.frame, minimized: window.minimized, hidden: false,
                                          otherSpace: window.otherSpace, zOrder: window.zOrder,
                                          element: fresh, icon: window.icon))
                } else {
                    NSRunningApplication(processIdentifier: window.pid)?.activate()
                }
                return
            }
            if window.minimized {
                _ = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            // Activation brings the app's main AND key window forward. Make the chosen window
            // both main and focused first, otherwise the app's other window (e.g. a second
            // browser window on another display) comes forward too.
            let app = AXUIElementCreateApplication(window.pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            _ = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, element)
            _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            // Bring forward ONLY the chosen (now front) window. Setting AXFrontmost or a plain
            // app activation raises every window of the app (e.g. both windows of a browser).
            if !TunlukFrontWindowOnly(window.pid) {
                if #available(macOS 14, *) {
                    NSRunningApplication(processIdentifier: window.pid)?.activate()
                } else {
                    NSRunningApplication(processIdentifier: window.pid)?.activate(options: .activateIgnoringOtherApps)
                }
            }
            // Activation is asynchronous: re-assert focus and raise once it has settled, in case
            // the app brought its previous key window back.
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.05) {
                _ = AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, element)
                _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            }
        } else {
            // CG-only (other Space / not exposed to AX) windows have no public AX identity.
            // `activate()` from a background app is often ignored since macOS 14, so ask
            // through AX to make the app frontmost and send it a "reopen" via openApplication,
            // which shows its window and lets macOS switch to that window's Space.
            let app = AXUIElementCreateApplication(window.pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            _ = AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            if let running = NSRunningApplication(processIdentifier: window.pid) {
                if let url = running.bundleURL {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                        if let error { logger.error("switcher reopen failed: \(error.localizedDescription)") }
                    }
                } else if #available(macOS 14, *) {
                    running.activate()
                } else {
                    running.activate(options: .activateIgnoringOtherApps)
                }
            }
        }
    }
}


/// Reads the per-display Space count from public preferences (no private API).
/// If anything is missing, answers "not single" so behaviour falls back to showing the window.
enum SpacesInfo {
    private static let lock = NSLock()
    private static var cache: (time: TimeInterval, value: (counts: [String: Int], separate: Bool)?)?

    static func singleSpace(at point: CGPoint) -> Bool {
        guard let info = load() else { return false }
        var count: UInt32 = 0
        var display: CGDirectDisplayID = 0
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0 else { return false }
        let key: String
        if !info.separate {
            key = "Main"
        } else if let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue(),
                  let text = CFUUIDCreateString(nil, uuid) as String? {
            key = CGDisplayIsMain(display) != 0 && info.counts[text] == nil ? "Main" : text
        } else { return false }
        guard let spaces = info.counts[key] else { return false }
        return spaces == 1
    }

    private static func load() -> (counts: [String: Int], separate: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if let cache, now - cache.time < 3 { return cache.value }
        let domain = "com.apple.spaces" as CFString
        CFPreferencesAppSynchronize(domain)
        guard let config = CFPreferencesCopyAppValue("SpacesDisplayConfiguration" as CFString, domain) as? [String: Any],
              let management = config["Management Data"] as? [String: Any],
              let monitors = management["Monitors"] as? [[String: Any]] else {
            cache = (now, nil)
            return nil
        }
        var counts: [String: Int] = [:]
        for monitor in monitors {
            guard let id = monitor["Display Identifier"] as? String,
                  let spaces = monitor["Spaces"] as? [Any], !spaces.isEmpty else { continue }
            counts[id] = max(counts[id] ?? 0, spaces.count)
        }
        guard !counts.isEmpty else { cache = (now, nil); return nil }
        let separate = (CFPreferencesCopyAppValue("spans-displays" as CFString, domain) as? Bool) != true
        let value = (counts: counts, separate: separate)
        cache = (now, value)
        return value
    }
}
