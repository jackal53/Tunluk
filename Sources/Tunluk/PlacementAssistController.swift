import AppKit
import TunlukCore

extension SwitchWindow {
    /// What VoiceOver reads for a switcher or snap-assist card: "app, title, state".
    var spokenLabel: String {
        let state = minimized ? L("Minimized", "Küçültüldü")
            : hidden ? L("Hidden", "Gizli")
            : otherSpace ? L("Other desktop", "Başka masaüstü") : nil
        return [appName, title.isEmpty ? L("(Untitled)", "(Başlıksız)") : title, state]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// Speaks a keyboard selection change. Does nothing unless VoiceOver is running.
func announceForVoiceOver(_ text: String) {
    guard NSWorkspace.shared.isVoiceOverEnabled else { return }
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
        .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
}

private final class AssistPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var key: ((UInt16, NSEvent.ModifierFlags) -> Bool)?
    var emptyClick: (() -> Void)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, key?(event.keyCode, event.modifierFlags) == true { return }
        // A click on the panel's empty area (not a card, not the scroller) leaves this side empty.
        if event.type == .leftMouseDown, let root = contentView?.superview ?? contentView {
            var v = root.hitTest(root.convert(event.locationInWindow, from: nil))
            while let x = v, !(x is WindowCard), !(x is NSScroller) { v = x.superview }
            if v == nil { emptyClick?(); return }
        }
        super.sendEvent(event)
    }
    override func keyDown(with event: NSEvent) {}   // unhandled keys: no system beep
}

private final class FlippedGrid: NSView {
    override var isFlipped: Bool { true }
}

private final class WindowCard: NSButton {
    var item: SwitchWindow!
    var thumbnail: NSImage? { didSet { needsDisplay = true } }
    var selected = false { didSet { needsDisplay = true; setAccessibilitySelected(selected) } }
    private var hovered = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let lift: CGFloat = selected ? 1 : 4
        let rect = bounds.insetBy(dx: lift, dy: lift)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        NSGraphicsContext.saveGraphicsState()
        if selected {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.45)
            shadow.shadowBlurRadius = 10
            shadow.shadowOffset = NSSize(width: 0, height: 3)
            shadow.set()
        }
        NSColor(white: 1, alpha: selected ? 0.13 : (hovered ? 0.10 : 0.05)).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        if selected {
            NSColor(srgbRed: 0.773, green: 0.773, blue: 0.773, alpha: 0.95).setStroke()
            shape.lineWidth = 2
        } else {
            NSColor(white: 1, alpha: hovered ? 0.28 : 0.12).setStroke()
            shape.lineWidth = 1
        }
        shape.stroke()

        let footer: CGFloat = 32
        let base = bounds.insetBy(dx: 4, dy: 4)   // constant so the thumbnail keeps the window's aspect when selected
        let stage = NSRect(x: base.minX + 8, y: base.minY + 8, width: base.width - 16, height: base.height - footer - 8)
        if stage.width > 1, stage.height > 1 {
            let image = thumbnail
            if let image, image.size.width > 0, image.size.height > 0 {
                let scale = min(stage.width / image.size.width, stage.height / image.size.height)
                let w = image.size.width * scale, h = image.size.height * scale
                let r = CGRect(x: stage.midX - w/2, y: stage.midY - h/2, width: w, height: h)
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).addClip()
                image.draw(in: r)
                NSGraphicsContext.restoreGraphicsState()
                NSColor(white: 1, alpha: 0.14).setStroke()
                let edge = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
                edge.lineWidth = 1
                edge.stroke()
            } else {
                let back = NSBezierPath(roundedRect: stage, xRadius: 10, yRadius: 10)
                NSColor(srgbRed: 0.03, green: 0.03, blue: 0.03, alpha: 0.45).setFill()
                back.fill()
                if let icon = item.icon {
                    let side = min(52, min(stage.width, stage.height) * 0.6)
                    icon.draw(in: CGRect(x: stage.midX - side/2, y: stage.midY - side/2, width: side, height: side))
                }
            }
        }
        item.icon?.draw(in: CGRect(x: base.minX + 10, y: base.maxY - 24, width: 16, height: 16))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (item.title as NSString).draw(in: CGRect(x: base.minX + 32, y: base.maxY - 24, width: max(1, base.width - 42), height: 16),
            withAttributes: [.font: BrandFont.nativeText(12),
                             .foregroundColor: NSColor(white: 1, alpha: selected ? 1 : 0.88), .paragraphStyle: style])
    }
}

private final class AssistGrid: NSVisualEffectView {
    let scroll = NSScrollView()
    let grid = FlippedGrid()
    let heading = NSTextField(labelWithString: L("Which window goes on this side?", "Bu tarafa hangi pencere gelsin?"))
    var cards: [WindowCard] = []
    var selection = 0
    var choose: ((Int) -> Void)?

    init(frame: CGRect, windows: [SwitchWindow]) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        heading.font = BrandFont.nativeText(12)
        heading.textColor = NSColor(srgbRed: 0.773, green: 0.773, blue: 0.773, alpha: 0.85)
        heading.lineBreakMode = .byTruncatingTail
        addSubview(heading)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = grid
        addSubview(scroll)
        for (index, item) in windows.enumerated() {
            let card = WindowCard()
            card.isBordered = false
            card.focusRingType = .none
            card.item = item
            card.setAccessibilityLabel(item.spokenLabel)
            card.toolTip = item.title
            card.tag = index
            card.target = self
            card.action = #selector(clicked(_:))
            cards.append(card)
            grid.addSubview(card)
        }
        select(0)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func clicked(_ sender: WindowCard) { choose?(sender.tag) }
    func select(_ i: Int) {
        guard cards.indices.contains(i) else { return }
        cards[selection].selected = false
        selection = i
        cards[i].selected = true
        cards[i].scrollToVisible(cards[i].bounds)
    }
    func announceSelection() {
        guard cards.indices.contains(selection) else { return }
        announceForVoiceOver(cards[selection].item.spokenLabel)
    }
    func remove(id: CGWindowID) {
        guard let i = cards.firstIndex(where: { $0.item.id == id }) else { return }
        let wasSelected = i == selection
        cards[i].removeFromSuperview()
        cards.remove(at: i)
        for (n, card) in cards.enumerated() { card.tag = n }
        guard !cards.isEmpty else { return }
        selection = min(wasSelected ? i : (i < selection ? selection - 1 : selection), cards.count - 1)
        cards[selection].selected = true
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let pad: CGFloat = bounds.width < 300 ? 12 : 20
        let top: CGFloat = 40
        heading.frame = CGRect(x: pad + 4, y: bounds.height - 32, width: bounds.width - 2*pad - 8, height: 16)
        scroll.frame = CGRect(x: pad, y: pad, width: max(1, bounds.width - 2*pad), height: max(1, bounds.height - top - pad))
        let width = scroll.contentSize.width
        let viewport = scroll.contentSize.height
        let gap: CGFloat = 6
        // Card = thumbnail at the window's own aspect + 24 pt side chrome + 48 pt label chrome (see WindowCard.draw).
        let aspects = cards.map { c -> CGFloat in
            let f = c.item.frame
            return f.width > 0 && f.height > 0 ? f.width / f.height : 1.6
        }
        let cap = max(100, min(viewport * 0.45, 320))
        let frames = PlacementAssistLayout.justifiedRows(in: CGSize(width: width, height: viewport), aspects: aspects, gap: gap,
                                                         insetX: 24, extraHeight: 48, maxThumbHeight: cap)
        grid.frame.size = CGSize(width: width, height: max(viewport, frames.map(\.maxY).max() ?? 0))
        for (card, frame) in zip(cards, frames) { card.frame = frame }
    }

    /// Up/down: card in the adjacent row whose horizontal center is closest. Nil when there is no such row.
    func verticalNeighbor(down: Bool) -> Int? {
        guard cards.indices.contains(selection) else { return nil }
        let cur = cards[selection].frame
        let rowsY = cards.map(\.frame.minY).filter { down ? $0 > cur.minY + 0.5 : $0 < cur.minY - 0.5 }
        guard let targetY = down ? rowsY.min() : rowsY.max() else { return nil }
        return cards.indices.filter { abs(cards[$0].frame.minY - targetY) < 0.5 }
            .min { abs(cards[$0].frame.midX - cur.midX) < abs(cards[$1].frame.midX - cur.midX) }
    }
}

final class PlacementAssistController {
    typealias Cell = (unit: CGRect, frame: CGRect)
    private var cells: [Cell] = []
    private var items: [SwitchWindow] = []
    private var panels: [AssistPanel] = []
    private var monitors: [Any] = []
    private var watch: Timer?
    private var catalog: Task<Void, Never>?
    private let previews = WindowSwitcherPreviewCache()
    private var place: ((SwitchWindow, Cell, @escaping (Bool) -> Void) -> Void)?
    private var busy = false
    private var escape: (() -> Void)?
    private var ended: (() -> Void)?
    private var observers: [NSObjectProtocol] = []

    func start(id: CGWindowID, anchor: AXWindow, display: DisplayInfo, targets: [Cell], excluded: Set<String>,
               anchorFrame: @escaping () -> CGRect?, restoreFocus: @escaping () -> Void, onEnd: @escaping () -> Void,
               pick: @escaping (SwitchWindow, Cell, @escaping (Bool) -> Void) -> Void) {
        ended = onEnd
        place = pick
        escape = restoreFocus
        observers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name("TunlukPreviewRevoked"), object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            for panel in self.panels {
                (panel.contentView as? AssistGrid)?.cards.forEach { $0.thumbnail = nil }
            }
        })
        // Monitor only for the lifetime of the picker, including its initial catalog request.
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in self?.dismiss() }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            if self?.panels.contains(where: { $0 === event.window }) != true { self?.dismiss() }
            return event
        }) { monitors.append(m) }
        // Display layout / Space change invalidates the cell geometry and the panels' Space.
        let dismissOn: [(NotificationCenter, Notification.Name)] = [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification)]
        for (center, name) in dismissOn {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.dismiss() })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            if !DisplayManager.displays().contains(display) { self?.dismiss() }
        })
        watch = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let expected = anchorFrame(), let actual = WindowServer.info(id), actual.pid == anchor.pid,
                  Geometry.isNear(actual.bounds, expected, tolerance: 4) else { self?.dismiss(); return }
        }
        previews.beginSession()
        catalog = Task.detached(priority: .userInitiated) { [weak self] in
            let all = SwitchWindowCatalog.collect(forAssist: true)
            guard !Task.isCancelled else { return }
            let others = all.filter { $0.id != id && !($0.element.map { CFEqual($0, anchor.element) } ?? false) }
            let candidates = all.filter { $0.id != id && $0.pid != ProcessInfo.processInfo.processIdentifier &&
                (excluded.isEmpty || !excluded.contains(NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier ?? "")) &&
                !($0.element.map { CFEqual($0, anchor.element) } ?? false) &&
                // Off-screen windows that Accessibility does not list can't be placed from here,
                // and some apps keep hidden helper windows that never show (e.g. a second "Claude").
                !($0.element == nil && $0.otherSpace) && Permissions.canControl(pid: $0.pid) }
            // Occupancy counts every window (also excluded apps / own windows), not only pickable ones.
            let occupied = others.filter { $0.zOrder != nil && !$0.hidden && !$0.minimized }
            let available = targets.filter { cell in
                !occupied.contains { Geometry.isNear($0.frame, cell.frame, tolerance: 4) }
            }
            // Apps that can open web pages count as browsers (no hard-coded list).
            let browserBundles = Set(NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https:")!)
                .compactMap { Bundle(url: $0)?.bundleIdentifier })
            let browsers = Set(candidates.map(\.pid).filter {
                browserBundles.contains(NSRunningApplication(processIdentifier: $0)?.bundleIdentifier ?? "")
            })
            let sorted = candidates.filter { item in
                !occupied.contains { $0.id == item.id && targets.contains { Geometry.isNear(item.frame, $0.frame, tolerance: 4) } }
            }.sorted { a,b in
                // Browsers first (always on the left), then the most recently used windows.
                let browserA = browsers.contains(a.pid), browserB = browsers.contains(b.pid)
                return browserA == browserB ? (a.zOrder ?? .max) < (b.zOrder ?? .max) : browserA
            }
            await MainActor.run { [weak self] in
                guard let self, self.ended != nil else { return }
                self.items = sorted
                self.cells = available
                self.present()
                guard !self.panels.isEmpty else { return }
                self.previews.refresh(ids: Set(sorted.map(\.id))) { [weak self] id, image in
                    for panel in self?.panels ?? [] {
                        (panel.contentView as? AssistGrid)?.cards.first { $0.item.id == id }?.thumbnail = image
                    }
                }
            }
        }
    }

    private func present() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        guard !cells.isEmpty, !items.isEmpty else { dismiss(); return }
        for cell in cells {
            let frame = Geometry.flip(cell.frame, primaryHeight: DisplayManager.primaryHeight)
            let panel = AssistPanel(contentRect: frame, styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .floating
            panel.collectionBehavior = [.fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            let grid = AssistGrid(frame: CGRect(origin: .zero, size: frame.size), windows: items)
            let cellOf: (AssistPanel?) -> Int? = { [weak self] p in self?.panels.firstIndex { $0 === p } }
            for card in grid.cards { card.thumbnail = previews.image(for: card.item.id) }
            panel.contentView = grid
            grid.choose = { [weak self, weak panel] in if let c = cellOf(panel) { self?.pick(item: $0, cell: c) } }
            panel.emptyClick = { [weak self] in self?.dismiss() }
            panel.key = { [weak self, weak grid, weak panel] key, mods in
                guard let self, let grid, let c = cellOf(panel) else { return false }
                if !mods.intersection([.command, .control, .option]).isEmpty { return false }
                var delta = 0
                switch key {
                case 53: let restore = self.escape; self.dismiss(); restore?(); return true
                case 36, 76: self.pick(item: grid.selection, cell: c); return true
                case 48:
                    let n = self.panels.count
                    if n > 1 {
                        let next = self.panels[(c + (mods.contains(.shift) ? n - 1 : 1)) % n]
                        next.makeKey()
                        (next.contentView as? AssistGrid)?.announceSelection()
                    }
                    return true
                case 123: delta = -1
                case 124: delta = 1
                case 125, 126:
                    if let next = grid.verticalNeighbor(down: key == 125) { grid.select(next); grid.announceSelection() }
                    return true
                default: return false
                }
                grid.select(max(0,min(grid.cards.count-1,grid.selection+delta)))
                grid.announceSelection()
                return true
            }
            panels.append(panel)
            let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            panel.alphaValue = animate ? 0 : 1
            panel.orderFrontRegardless()
            if animate {
                let scale = CABasicAnimation(keyPath: "transform.scale")
                scale.fromValue = 0.96
                scale.toValue = 1
                scale.duration = 0.18
                scale.timingFunction = CAMediaTimingFunction(name: .easeOut)
                grid.layer?.add(scale, forKey: "appear")
                NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 1 }
            }
        }
        panels.first?.makeKeyAndOrderFront(nil)
    }

    private func pick(item: Int, cell: Int) {
        guard ended != nil, !busy, items.indices.contains(item), cells.indices.contains(cell),
              panels.indices.contains(cell) else { return }
        busy = true
        let picked = items[item]
        place?(picked, cells[cell]) { [weak self] ok in
            guard let self, self.ended != nil else { return }
            self.busy = false
            let c = cell
            guard ok, self.cells.indices.contains(c), self.panels.indices.contains(c) else { NSSound.beep(); return }
            self.cells.remove(at: c)
            let gone = self.panels.remove(at: c)
            gone.key = nil
            gone.emptyClick = nil
            gone.orderOut(nil)
            self.items.removeAll { $0.id == picked.id }
            guard !self.cells.isEmpty, !self.items.isEmpty else { self.dismiss(); return }
            for panel in self.panels { (panel.contentView as? AssistGrid)?.remove(id: picked.id) }
            self.panels[min(c, self.panels.count - 1)].makeKey()
        }
    }

    func dismiss() {
        catalog?.cancel()
        catalog = nil
        previews.endSession()
        watch?.invalidate()
        watch = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        let old = panels
        old.forEach { $0.key = nil; $0.orderOut(nil) }
        panels.removeAll()
        DispatchQueue.main.async { _ = old }   // outlive an in-flight sendEvent
        items.removeAll()
        busy = false
        place = nil
        escape = nil
        let completion = ended
        ended = nil
        completion?()
    }

#if tunluk_dev
    @MainActor static func render(to path: String) throws {
        let titles = [L("My Documents", "Belgelerim"), L("Weekly plan", "Haftalık plan"), L("Research notes", "Araştırma notları"),
                      L("Design resources", "Tasarım kaynakları"), L("Inbox", "Gelen kutusu")]
        let apps = ["Finder", "Calendar", "Notes", "Mail", "Safari"]
        let ids = ["com.apple.finder", "com.apple.iCal", "com.apple.Notes", "com.apple.mail", "com.apple.Safari"]
        let aspects: [CGFloat] = [0.75, 1.6, 1.78, 1.0, 0.9]
        let windows = titles.indices.map { i in
            SwitchWindow(id: UInt32(i+1), pid: 0, title: titles[i], appName: apps[i], frame: CGRect(x: 0, y: 0, width: 1000 * aspects[i], height: 1000),
                minimized: false, hidden: false, otherSpace: false, zOrder: i, element: nil,
                icon: NSWorkspace.shared.urlForApplication(withBundleIdentifier: ids[i]).map { NSWorkspace.shared.icon(forFile: $0.path) })
        }
        func fake(_ c1: NSColor, _ c2: NSColor, aspect: CGFloat) -> NSImage {
            let size = NSSize(width: 1200 * min(1, aspect), height: 1200 / max(1, aspect))
            let img = NSImage(size: size)
            img.lockFocus()
            NSGradient(starting: c1, ending: c2)?.draw(in: NSRect(origin: .zero, size: size), angle: 35)
            NSColor(white: 1, alpha: 0.18).setFill()
            NSRect(x: 0, y: size.height - 60, width: size.width, height: 60).fill()
            NSRect(x: 60, y: 120, width: size.width * 0.45, height: 24).fill()
            NSRect(x: 60, y: 180, width: size.width * 0.6, height: 24).fill()
            img.unlockFocus()
            return img
        }
        let colors: [(NSColor, NSColor)] = [(.systemIndigo, .systemTeal), (.systemOrange, .systemPink), (.systemGreen, .systemBlue), (.darkGray, .black), (.systemPurple, .systemRed)]
        let thumbs = colors.indices.map { fake(colors[$0].0, colors[$0].1, aspect: aspects[$0]) }
        func shot(_ size: CGSize, _ out: String) throws {
            let view = AssistGrid(frame: CGRect(origin: .zero, size: size), windows: windows)
            for (i, card) in view.cards.enumerated() where i < thumbs.count { card.thumbnail = thumbs[i] }
            view.select(1)
            let host = NSPanel(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: true)
            host.contentView = view
            view.layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: URL(fileURLWithPath: out), options: .atomic)
        }
        try shot(CGSize(width: 756, height: 945), path)                       // tall half-screen area
        try shot(CGSize(width: 1512, height: 520), path.replacingOccurrences(of: ".png", with: "-wide.png"))
    }
#endif
}
