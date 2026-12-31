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
    var undecided = false   // fast list only: not yet seen by a full scan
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

    // Keep icons only for this scan. Cache missing icons too.
    private struct ScanIcons {
        private var values: [pid_t: NSImage?] = [:]

        mutating func icon(for app: NSRunningApplication) -> NSImage? {
            let pid = app.processIdentifier
            if let cached = values[pid] { return cached }
            let icon = app.icon
            values.updateValue(icon, forKey: pid)
            return icon
        }
    }

    private static func ownTitledWindow(_ item: [String: Any], info: WindowInfo,
                                        index: Int, icons: inout ScanIcons) -> SwitchWindow? {
        guard info.layer == 0, info.bounds.width >= 200, info.bounds.height >= 100,
              let title = item[kCGWindowName as String] as? String, !title.isEmpty else { return nil }
        return SwitchWindow(id: info.id, pid: info.pid, title: title, appName: "Tunluk",
                            frame: info.bounds, minimized: false, hidden: false, otherSpace: false,
                            zOrder: index, element: nil, icon: icons.icon(for: .current))
    }

    private static func frameMatches(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) + abs(lhs.minY - rhs.minY)
            + abs(lhs.width - rhs.width) + abs(lhs.height - rhs.height) < 60
    }

    /// Window-server title; empty without Screen Recording. Replaceable so a test can
    /// simulate that without touching permissions.
    static var serverTitle: ([String: Any]) -> String = { $0[kCGWindowName as String] as? String ?? "" }

    /// Empty helper windows found by the last full scan; the CG list alone cannot tell them apart.
    private static let hiddenShells = HiddenWindowMemory()

    /// Extra AX reads happen only for dialogs without a server title (see WindowCardFilter).
    private static func isEmptyShell(_ element: AXUIElement, subrole: String, cgTitle: String,
                                     budget: AXScanBudget) -> Bool {
        guard subrole == "AXDialog", cgTitle.isEmpty else { return false }
        func flag(_ name: String) -> Bool? { budget.attribute(element, name) as? Bool }
        return WindowCardFilter.isEmptyShell(
            subrole: subrole, title: budget.attribute(element, kAXTitleAttribute) as? String,
            cgTitle: cgTitle, minimized: flag(kAXMinimizedAttribute),
            modal: { flag(kAXModalAttribute) }, main: { flag(kAXMainAttribute) },
            focused: { flag(kAXFocusedAttribute) },
            children: {
                guard let list = budget.attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
                let buttons = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute,
                               kAXZoomButtonAttribute, kAXFullScreenButtonAttribute]
                    .compactMap { budget.attribute(element, $0) }
                var result: [WindowCardFilter.Child] = []
                for child in list {
                    guard let role = budget.attribute(child, kAXRoleAttribute) as? String else { return nil }
                    if role == (kAXStaticTextRole as String) {
                        result.append(.staticText(budget.attribute(child, kAXValueAttribute) as? String))
                    } else if buttons.contains(where: { CFEqual($0, child) }) {
                        result.append(.titleBarButton)
                    } else {
                        return [.other] // Real content: no need to read the rest.
                    }
                }
                return result
            })
    }

    static func visibleOnly() -> [SwitchWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                             kCGNullWindowID) as? [[String: Any]] ?? []
        let apps = Dictionary(catalogApplications
            .filter { eligible($0) && $0.processIdentifier > 0 && $0.processIdentifier != ownPID }
            .map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        var icons = ScanIcons()
        var ownWindows: [SwitchWindow] = []
        var windows = raw.enumerated().compactMap { index, item -> SwitchWindow? in
            guard let info = WindowInfo(item) else { return nil }
            if info.pid == ownPID {
                if let window = ownTitledWindow(item, info: info, index: index, icons: &icons) {
                    ownWindows.append(window)
                }
                return nil
            }
            guard info.layer == 0,
                  info.bounds.width >= 80, info.bounds.height >= 60,
                  (item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let app = apps[info.pid],
                  WindowIdentity.showsCard(id: info.id, pid: info.pid, title: serverTitle(item),
                                           memory: hiddenShells) else { return nil }
            let name = app.localizedName
            var card = SwitchWindow(id: info.id, pid: info.pid,
                                title: serverTitle(item).isEmpty ? name ?? L("Window", "Pencere") : serverTitle(item),
                                appName: name ?? L("App", "Uygulama"), frame: info.bounds,
                                minimized: false, hidden: app.isHidden, otherSpace: false, zOrder: index,
                                element: nil, icon: icons.icon(for: app))
            card.undecided = hiddenShells.isUndecided(id: info.id, pid: info.pid, cgTitle: serverTitle(item))
            return card
        }
        windows.append(contentsOf: ownWindows)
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
            return (info, index, serverTitle(item))
        }
        if Task.isCancelled { return [] }
        let frontToBack = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { WindowInfo($0)?.id }
        let onScreenIDs = Set(frontToBack)
        let depth = Dictionary(frontToBack.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let apps = catalogApplications.filter {
            eligible($0) && $0.processIdentifier > 0 && $0.processIdentifier != ownPID
        }
        let appByPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        var icons = ScanIcons()
        var result: [SwitchWindow] = []
        var usedIDs = Set<CGWindowID>()
        var hiddenIDs = Set<CGWindowID>()
        if !raw.isEmpty { hiddenShells.prune(keeping: Set(raw.compactMap { WindowInfo($0)?.id })) }
        // Under the AX time budget, ask the apps with front-most on-screen windows first so a
        // slow app can only drop the least relevant entries (CG entries are still added below).
        var frontRank: [pid_t: Int] = [:]
        for (info, index, _) in visible where onScreenIDs.contains(info.id) {
            frontRank[info.pid] = min(frontRank[info.pid] ?? .max, index)
        }
        let prioritized = apps.sorted { (frontRank[$0.processIdentifier] ?? .max) < (frontRank[$1.processIdentifier] ?? .max) }
        let budget = AXScanBudget(seconds: 0.4, cap: 0.15)
        // Apps whose AX window list was read completely: AX already lists every real window
        // of theirs on the current Space, so extra on-screen CG windows are helper surfaces
        // (fullscreen toolbars, bubbles, popups) and must not become cards.
        var axCompletePIDs = Set<pid_t>()
        var axCardFrames: [pid_t: [CGRect]] = [:]
        var axNonStandardFrames: [pid_t: [CGRect]] = [:]
        for app in prioritized {
            if Task.isCancelled { return [] }
            if budget.expired { break }
            let pid = app.processIdentifier
            let axApp = AXUIElementCreateApplication(pid)
            guard let windows = budget.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            var complete = true
            var hasStandard = false
            var matchedShells: [(id: CGWindowID, empty: Bool)] = []
            defer { if complete { axCompletePIDs.insert(pid) } }
            // Read all windows of the app first: matching must see them together.
            var found: [(element: AXUIElement, subrole: String?, info: WindowIdentity.Element)] = []
            for element in windows {
                if Task.isCancelled { return [] }
                if budget.expired { complete = false; break }
                let asked = ProcessInfo.processInfo.systemUptime
                guard let roleName = budget.attribute(element, kAXRoleAttribute) as? String else {
                    complete = false
                    // A timeout: this app is napping or hung; leave the budget to the others.
                    if ProcessInfo.processInfo.systemUptime - asked >= 0.1 { break }
                    continue
                }
                guard roleName == (kAXWindowRole as String) else { continue }
                let subroleName = budget.attribute(element, kAXSubroleAttribute) as? String
                if subroleName == nil { complete = false }
                if subroleName == (kAXStandardWindowSubrole as String) { hasStandard = true }
                let ax = AXWindow(element: element, pid: pid)
                guard let frame = ax.frame(using: budget) else { complete = false; continue }
                if let subroleName, subroleName != (kAXStandardWindowSubrole as String), subroleName != "AXDialog" {
                    axNonStandardFrames[pid, default: []].append(frame)
                    continue
                }
                guard frame.width >= 80, frame.height >= 60 else { continue }
                let title = (budget.attribute(element, kAXTitleAttribute) as? String) ?? ""
                let minimized = (budget.attribute(element, kAXMinimizedAttribute) as? Bool) ?? false
                guard !budget.expired else { complete = false; break }
                // Cards outlive the scan. Restore the normal timeout before handing one off.
                guard AXUIElementSetMessagingTimeout(element, 0.15) == .success else { complete = false; continue }
                if subroleName != nil { axCardFrames[pid, default: []].append(frame) }
                found.append((element, subroleName, .init(title: title, frame: frame, minimized: minimized,
                                                          opaque: subroleName == nil)))
            }
            // Front to back, as the elimination proof needs.
            let own = visible.filter { $0.0.pid == pid }
                .sorted { (depth[$0.0.id] ?? .max) < (depth[$1.0.id] ?? .max) }
            let server = own.map {
                WindowIdentity.Server(id: $0.0.id, title: $0.2, frame: $0.0.bounds, onScreen: onScreenIDs.contains($0.0.id))
            }
            // Look-alikes left open get the same proof activation uses, so they keep their
            // thumbnail. No hit test (an extra AX call) unless there is such a group.
            let elements = found.map { $0.info }
            let matches = WindowIdentity.completing(
                WindowIdentity.match(elements: elements, windows: server), elements: elements, windows: server,
                ghosts: Set(server.filter { hiddenShells.hides(id: $0.id, pid: pid, cgTitle: $0.title) }.map { $0.id }),
                front: { hitTest(axApp, at: $0.frame, among: found.map { $0.element }, budget: budget) })
            let lookalikes = WindowIdentity.interchangeable(matches, elements: elements, windows: server)
            // Unmatched AX windows absorb a CG twin (z-order for sorting, no second card).
            let unmatched = found.indices.filter {
                matches[$0] == nil && lookalikes[$0] == nil && !found[$0].info.opaque
            }
            let free = server.indices.filter { !matches.contains($0) && !lookalikes.values.contains($0) }
            var absorbed: [Int: Int] = [:]
            for (slot, index) in zip(unmatched, WindowIdentity.absorb(elements: unmatched.map { found[$0].info },
                                                                     windows: free.map { server[$0] })) {
                if let index { absorbed[slot] = free[index]; usedIDs.insert(server[free[index]].id) }
            }
            for (i, entry) in found.enumerated() {
                if Task.isCancelled { return [] }
                guard let subrole = entry.subrole else { continue }   // its CG card stands for it
                let element = entry.element
                let title = entry.info.title, frame = entry.info.frame, minimized = entry.info.minimized
                if let k = lookalikes[i] {
                    let (info, z, _) = own[k]
                    usedIDs.insert(info.id)
                    result.append(SwitchWindow(id: info.id, pid: pid,
                                               title: title.isEmpty ? (app.localizedName ?? L("Window", "Pencere")) : title,
                                               appName: app.localizedName ?? L("App", "Uygulama"), frame: info.bounds,
                                               minimized: false, hidden: app.isHidden, otherSpace: false,
                                               zOrder: z, element: nil, icon: icons.icon(for: app)))
                    continue
                }
                let matched = matches[i].map { own[$0] }
                if let matched {
                    usedIDs.insert(matched.0.id)
                    matchedShells.append((matched.0.id, isEmptyShell(element, subrole: subrole,
                                                                    cgTitle: matched.2, budget: budget)))
                    // The check may have shortened the element's timeout; restore it for the card.
                    AXUIElementSetMessagingTimeout(element, 0.15)
                }
                // AX exposes no public window ID; unmatched windows get a
                // temporary unique key. They cannot have a screenshot cache.
                let id = matched?.0.id ?? (0xF0000000 | CGWindowID(result.count + 1))
                let z = matched.flatMap { onScreenIDs.contains($0.0.id) ? $0.1 : nil }
                    ?? absorbed[i].flatMap { server[$0].onScreen ? own[$0].1 : nil }
                result.append(SwitchWindow(id: id, pid: pid,
                                           title: title.isEmpty ? (app.localizedName ?? L("Window", "Pencere")) : title,
                                           appName: app.localizedName ?? L("App", "Uygulama"), frame: frame,
                                           minimized: minimized, hidden: app.isHidden,
                                           otherSpace: !minimized && !app.isHidden && matched != nil && !onScreenIDs.contains(id),
                                           zOrder: z, element: element, icon: icons.icon(for: app)))
            }
            for window in matchedShells {
                let hidden = WindowCardFilter.hides(emptyShell: window.empty, appHasStandardWindow: hasStandard)
                // A cut-off scan may not have reached the standard window: keep the earlier verdict.
                if window.empty && !hidden && !complete { continue }
                hiddenShells.record(id: window.id, pid: pid, hidden: hidden)
                if hidden { hiddenIDs.insert(window.id) }
            }
            // A full read that did not call a window a ghost again forgets the old verdict.
            if complete && !budget.expired {
                for window in server where !hiddenIDs.contains(window.id) {
                    hiddenShells.record(id: window.id, pid: pid, hidden: false)
                }
            }
        }
        result.removeAll { hiddenIDs.contains($0.id) }
        // .optionAll can expose windows from other Spaces even when kAXWindowsAttribute does not.
        func key(_ pid: pid_t, _ title: String, _ f: CGRect) -> String {
            WindowSwitchLogic.dedupeKey(pid: pid, title: title, x: f.minX, y: f.minY, width: f.width, height: f.height)
        }
        var seen = Set(result.map { key($0.pid, $0.title, $0.frame) })
        for (info, index, title) in visible where !usedIDs.contains(info.id) {
            guard let app = appByPID[info.pid],
                  WindowIdentity.showsCard(id: info.id, pid: info.pid, title: title,
                                           memory: hiddenShells) else { continue }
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
                                       element: nil, icon: icons.icon(for: app)))
        }
        // Everything this scan saw is decided; remembered helpers stay hidden.
        for (info, _, _) in visible { hiddenShells.judge(id: info.id, pid: info.pid) }
        if forAssist { return result }
        // Tunluk's own titled windows (Settings): not reachable through AX from our own
        // process without risking a self-deadlock, so take them straight from the CG list.
        for (index, item) in raw.enumerated() {
            guard let info = WindowInfo(item), info.pid == ownPID, onScreenIDs.contains(info.id),
                  let window = ownTitledWindow(item, info: info, index: index, icons: &icons) else { continue }
            result.append(window)
        }
        return applyFilters(result)
    }

    static func focusedWindowFrame(of pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        let budget = AXScanBudget(seconds: 0.15, cap: 0.15)
        guard let element = budget.attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        return AXWindow(element: element as! AXUIElement, pid: pid).frame(using: budget)
    }

    /// Index of the app's own topmost window under the centre of `frame`; other apps above
    /// do not count.
    private static func hitTest(_ app: AXUIElement, at frame: CGRect, among windows: [AXUIElement],
                                budget: AXScanBudget) -> Int? {
        let hit: AXUIElement? = budget.request { remaining in
            guard AXUIElementSetMessagingTimeout(app, remaining) == .success else { return nil }
            var result: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(frame.midX), Float(frame.midY),
                                                   &result) == .success else { return nil }
            return result
        }
        guard let hit else { return nil }
        let holder = budget.attribute(hit, kAXWindowAttribute) ?? hit
        return windows.firstIndex { CFEqual($0, holder) }
    }

    /// What to do for a card without an AX element; `element` goes with `.raise`.
    /// `candidates`: look-alikes worth a trial raise when nothing proved one of them.
    static func resolveElement(_ window: SwitchWindow)
        -> (action: WindowIdentity.Activation, element: AXUIElement?, candidates: [AXUIElement]) {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        let server = rows.compactMap { row -> WindowIdentity.Server? in
            guard let info = WindowInfo(row), info.pid == window.pid, info.layer == 0,
                  info.bounds.width >= 80, info.bounds.height >= 60,
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0 else { return nil }
            return .init(id: info.id, title: serverTitle(row),
                         frame: info.bounds, onScreen: true)
        }
        let ghosts = Set(server.filter { hiddenShells.hides(id: $0.id, pid: window.pid, cgTitle: $0.title) }.map { $0.id })
        var found: [(AXUIElement, WindowIdentity.Element)] = []
        func decide(_ target: WindowIdentity.Server?, budget: AXScanBudget? = nil,
                    app: AXUIElement? = nil) -> WindowIdentity.Activation {
            WindowIdentity.decide(
                target: target, others: server, elements: found.map { $0.1 }, ghosts: ghosts,
                appIsFrontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
                front: {
                    guard let target, let budget, let app else { return nil }
                    return hitTest(app, at: target.frame, among: found.map { $0.0 }, budget: budget)
                },
                expired: { budget?.expired ?? false })
        }
        guard let target = server.first(where: { $0.id == window.id }) else { return (decide(nil), nil, []) }
        let budget = AXScanBudget(seconds: 0.25, cap: 0.15)
        let app = AXUIElementCreateApplication(window.pid)
        guard let windows = budget.attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return (decide(target), nil, []) }
        for element in windows {
            let subrole = budget.attribute(element, kAXSubroleAttribute) as? String
            if let subrole, subrole != (kAXStandardWindowSubrole as String), subrole != "AXDialog" { continue }
            // An unknown frame could be anywhere, so it counts against the target's own.
            let frame = AXWindow(element: element, pid: window.pid).frame(using: budget)
            let title = budget.attribute(element, kAXTitleAttribute) as? String ?? ""
            let minimized = budget.attribute(element, kAXMinimizedAttribute) as? Bool ?? false
            found.append((element, .init(title: title, frame: frame ?? target.frame, minimized: minimized,
                                         opaque: subrole == nil || frame == nil)))
        }
        let action = decide(target, budget: budget, app: app)
        if case .raise(let i) = action { return (action, found[i].0, []) }
        // Minimized ones are never restored on trial.
        let candidates = found.filter {
            !$0.1.minimized && !$0.1.opaque && Geometry.isNear($0.1.frame, target.frame)
        }.map { $0.0 }
        return (action, nil, candidates)
    }

    /// Raises look-alikes one by one until the window server shows that the chosen id came up.
    /// Runs on the activation queue; bounded in count and time. `began`: when the choice was
    /// made. `doubt`: when an earlier trial started that got no answer. `element` goes with `.raised`.
    static func verifiedRaise(_ window: SwitchWindow, candidates: [AXUIElement], began: TimeInterval,
                              background: Bool, doubt: TimeInterval? = nil, isCurrent: () -> Bool)
        -> (outcome: WindowIdentity.RaiseOutcome, element: AXUIElement?) {
        func interrupted() -> WindowIdentity.RaiseOutcome? {
            let sinceInput = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown].map {
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
            }.min() ?? .infinity
            return WindowIdentity.interruption(isCurrent: isCurrent(), sinceInput: sinceInput,
                                               elapsed: ProcessInfo.processInfo.systemUptime - began)
        }
        // The app's windows front to back, and which of them look like the chosen one.
        func order() -> (all: [CGWindowID], group: [CGWindowID]) {
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                  kCGNullWindowID) as? [[String: Any]] ?? []
            let infos = rows.compactMap { row -> WindowInfo? in
                guard let info = WindowInfo(row), info.pid == window.pid, info.layer == 0,
                      info.bounds.width >= 80, info.bounds.height >= 60,
                      (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                      !hiddenShells.hides(id: info.id, pid: info.pid, cgTitle: serverTitle(row)) else { return nil }
                return info
            }
            return (infos.map { $0.id }, infos.filter { Geometry.isNear($0.bounds, window.frame) }.map { $0.id })
        }
        func raise(_ element: AXUIElement) -> Bool {
            AXUIElementSetMessagingTimeout(element, 0.15) == .success
                && AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
        }
        let first = order()
        guard candidates.count > 1, let depth = first.group.firstIndex(of: window.id) else {
            return (interrupted() ?? .gaveUp, nil)
        }
        let inFront = first.all.first == window.id
        let budget = AXScanBudget(seconds: 0.15, cap: 0.15)
        let hit = inFront ? nil : hitTest(AXUIElementCreateApplication(window.pid), at: window.frame,
                                          among: candidates, budget: budget)
        var plan = VerifiedRaise(target: window.id, order: WindowIdentity.raiseOrder(
            count: candidates.count, depth: depth, front: hit), front: first.group.first, frontElement: hit,
            inFront: inFront, background: background, doubtful: doubt != nil)
        let group = Set(first.group)
        var current = first.all
        // The new order arrives a moment later; unchanged after the wait means unchanged.
        func wait(_ seconds: TimeInterval) -> CGWindowID? {
            let before = current, until = ProcessInfo.processInfo.systemUptime + seconds
            repeat {
                Thread.sleep(forTimeInterval: 0.004)
                current = order().all
                if let id = VerifiedRaise.moved(before: before, after: current, group: group) { return id }
            } while ProcessInfo.processInfo.systemUptime < until
            return nil
        }
        let start = ProcessInfo.processInfo.systemUptime
        var oldest = doubt
        var step = plan.next(moved: nil)
        trial: while true {
            if let stop = interrupted() { return (stop, nil) }
            switch step {
            case .raise(let i):
                // Out of time, or an app that stopped answering: no further calls.
                guard ProcessInfo.processInfo.systemUptime - start < 1.2 else { break trial }
                guard raise(candidates[i]) else { return (.gaveUp, nil) }
                let asked = ProcessInfo.processInfo.systemUptime
                let id = wait(0.2)
                if id == nil { oldest = oldest ?? asked }
                step = plan.next(moved: id)
            case .confirm:
                let late = oldest.map { ProcessInfo.processInfo.systemUptime - $0 + 0.05 } ?? 0
                let id = wait(min(max(late, 0.2), 0.6))
                if id != nil { oldest = nil }
                step = plan.next(moved: id)
            case .done(let i):
                // A new peer may have appeared, or the target disappeared during confirmation.
                guard order().group.first == window.id else { return (.gaveUp, nil) }
                return (.raised, candidates[i])
            case .giveUp: break trial
            }
        }
        if plan.ignored { return (.ignored, nil) }
        // Leave the order as it was found.
        if let i = plan.restore { _ = raise(candidates[i]) }
        return (.gaveUp, nil)
    }

    static func activate(_ window: SwitchWindow, isCurrent: @escaping () -> Bool = { true }) {
        let began = ProcessInfo.processInfo.systemUptime
        func live() -> Bool {
            guard isCurrent() else { return false }
            if window.id >= 0xF0000000 { return window.element != nil }
            if let info = WindowServer.info(window.id) {
                return info.id == window.id && info.pid == window.pid
            }
            // A minimized window can disappear from optionIncludingWindow while
            // retaining its ID in optionAll. Never substitute a sibling by frame.
            guard window.minimized, let element = window.element else { return false }
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == window.pid,
                  let all = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
            else { return false }
            return all.contains { row in
                guard (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value == window.id,
                      let info = WindowInfo(row) else { return false }
                return info.pid == owner
            } && isCurrent()
        }
        guard live() else { return }
        if window.pid == ProcessInfo.processInfo.processIdentifier {
            DispatchQueue.main.async {
                guard live(), let target = NSApp.windows.first(where: { $0.windowNumber == Int(window.id) }) else { return }
                NSApp.activate(ignoringOtherApps: true)
                if target.isMiniaturized { target.deminiaturize(nil) }
                target.makeKeyAndOrderFront(nil)
            }
            return
        }
        if window.hidden { _ = NSRunningApplication(processIdentifier: window.pid)?.unhide() }
        // Brings forward ONLY the front window. Setting AXFrontmost or a plain app activation
        // raises every window of the app (e.g. both windows of a browser).
        func bringForward() {
            guard !TunlukFrontWindowOnly(window.pid) else { return }
            if #available(macOS 14, *) {
                NSRunningApplication(processIdentifier: window.pid)?.activate()
            } else {
                NSRunningApplication(processIdentifier: window.pid)?.activate(options: .activateIgnoringOtherApps)
            }
        }
        var element = window.element
        if element == nil {
            // A CG-only card is raised only when identified beyond doubt.
            let (action, found, candidates) = resolveElement(window)
            switch action {
            case .raise: element = found
            case .appLevel: break
            case .front, .nothing:
                func frontmost() -> Bool {
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid
                }
                let active = frontmost(), started = ProcessInfo.processInfo.systemUptime
                let trial = verifiedRaise(window, candidates: candidates, began: began,
                                          background: !active, isCurrent: isCurrent)
                switch WindowIdentity.afterTrial(trial.outcome, appIsFrontmost: active) {
                case .focus: element = trial.element
                case .bringForward:
                    logger.info("switcher target ambiguous, app brought forward")
                    if live() { bringForward() }
                    return
                case .bringForwardAndRetry:
                    // Some apps order their windows only while active.
                    guard live() else { return }
                    bringForward()
                    let until = ProcessInfo.processInfo.systemUptime + 0.5
                    while !frontmost(), ProcessInfo.processInfo.systemUptime < until {
                        Thread.sleep(forTimeInterval: 0.01)
                    }
                    guard frontmost(), live() else { return }
                    let second = verifiedRaise(window, candidates: candidates, began: began,
                                               background: false, doubt: started, isCurrent: isCurrent)
                    guard second.outcome == .raised else { return }
                    element = second.element
                case .nothing: return
                }
            }
        }
        if let element {
            AXUIElementSetMessagingTimeout(element, 0.15)
            // A dead/closed window: skip the rest instead of paying every timeout.
            var probe: CFTypeRef?
            let state = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &probe)
            // Never substitute a similarly sized neighbour for a closed window.
            guard state == .success, live() else { return }
            if window.minimized {
                guard isCurrent() else { return }
                let result = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                guard result == .success || result == .cannotComplete else { return }
                // Runs on the serial activation queue. Never select a replacement window.
                let restored = WindowSwitchLogic.awaitRestore(current: isCurrent, minimized: {
                    var value: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &value) == .success else { return nil }
                    return value as? Bool
                }, now: { ProcessInfo.processInfo.systemUptime },
                   pause: { Thread.sleep(forTimeInterval: 0.04) })
                guard restored, live() else { return }
            }
            // Activation brings the app's main AND key window forward. Make the chosen window
            // both main and focused first, otherwise the app's other window (e.g. a second
            // browser window on another display) comes forward too.
            let app = AXUIElementCreateApplication(window.pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            guard isCurrent() else { return }
            _ = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            guard isCurrent() else { return }
            _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            guard isCurrent() else { return }
            _ = AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, element)
            guard isCurrent() else { return }
            _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            guard live() else { return }
            bringForward() // the chosen window is the front one now
            // Activation is asynchronous: re-assert focus and raise once it has settled, in case
            // the app brought its previous key window back.
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.05) {
                guard live(), AXIsProcessTrusted() else { return }
                _ = AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, element)
                guard isCurrent() else { return }
                _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            }
        } else {
            guard live() else { return }
            // CG-only (other Space / not exposed to AX) windows have no public AX identity.
            // `activate()` from a background app is often ignored since macOS 14, so ask
            // through AX to make the app frontmost and send it a "reopen" via openApplication,
            // which shows its window and lets macOS switch to that window's Space.
            let app = AXUIElementCreateApplication(window.pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            _ = AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            guard live() else { return }
            if let running = NSRunningApplication(processIdentifier: window.pid) {
                if let url = running.bundleURL {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                        if error != nil { logger.error("switcher reopen failed") }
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
