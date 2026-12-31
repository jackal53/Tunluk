import AppKit
import TunlukCore

final class MenuBarController: NSObject, NSMenuDelegate {
    private let settings: Settings
    private let drag: DragController
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    /// Wired by AppDelegate to the keyboard-tiling placement path.
    var canPlace: (pid_t) -> Bool = { _ in false }
    var place: (pid_t, SnapZone) -> Bool = { _, _ in false }

    // Per-open state, captured in menuNeedsUpdate before anything else.
    private var target: NSRunningApplication?
    private var header: StatusHeaderView?
    private var activeOnlyItems: [NSMenuItem] = []
    private var appSectionItems: [NSMenuItem] = []
    private var inactiveOnlyItems: [NSMenuItem] = []
    private var pauseSeparator: NSMenuItem?

    init(settings: Settings, drag: DragController) {
        self.settings = settings
        self.drag = drag
        super.init()
        refresh()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        // "enabled" can also be flipped from the Settings window; keep the dimmed icon in sync.
        for key in Self.observedKeys { UserDefaults.standard.addObserver(self, forKeyPath: key, options: [], context: nil) }
    }

    private static let observedKeys = ["enabled", "pausedUntil"]

    deinit { for key in Self.observedKeys { UserDefaults.standard.removeObserver(self, forKeyPath: key) } }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if let keyPath, Self.observedKeys.contains(keyPath) {
            DispatchQueue.main.async { [weak self] in
                self?.refresh()
                NotificationCenter.default.post(name: .placementActivityChanged, object: nil)
            }
        }
        else { super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context) }
    }

    /// Menu-bar glyph derived from the Tunluk logo: the four window panes of the 700-pt logo
    /// grid (horizontal divider y 230–330, upper divider x 446–546, lower divider x 300–400),
    /// clipped to the logo's rounded square. Drawn as a vector template image.
    private static func logoImage(badge: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let inset: CGFloat = 1, s: CGFloat = 16 / 700
            func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
                NSRect(x: inset + x * s, y: inset + y * s, width: w * s, height: h * s)
            }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r(0, 0, 700, 700), xRadius: 170 * s, yRadius: 170 * s).addClip()
            NSColor.black.setFill()
            for pane in [r(0, 0, 446, 230), r(546, 0, 154, 230), r(0, 330, 300, 370), r(400, 330, 300, 370)] {
                NSBezierPath(roundedRect: pane, xRadius: 60 * s, yRadius: 60 * s).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            if badge {
                // Dot at the lower right: a clear ring cut out first so it stays readable, still one template colour.
                let c = NSPoint(x: 14.5, y: 14.5)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: c.x - 4.6, y: c.y - 4.6, width: 9.2, height: 9.2)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: c.x - 3.1, y: c.y - 3.1, width: 6.2, height: 6.2)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = L("Tunluk", "Tunluk")
        return image
    }

    func refresh() {
        let trusted = Permissions.isTrusted
        let status = MenuState.status(enabled: settings.enabled, pausedUntil: settings.pausedUntil, now: Date())
        var paused = false
        if case .paused = status { paused = true }
        statusItem.button?.image = Self.logoImage(badge: paused || !trusted)
        statusItem.button?.appearsDisabled = !settings.enabled || !trusted
        header?.update(status: status, trusted: trusted)
    }

    // Rebuilt on open: always current, costs nothing while closed.
    func menuNeedsUpdate(_ menu: NSMenu) {
        // Capture the frontmost app first: nothing below may change it.
        let front = NSWorkspace.shared.frontmostApplication
        target = (front == nil || front?.processIdentifier == ProcessInfo.processInfo.processIdentifier) ? nil : front
        menu.removeAllItems()
        activeOnlyItems = []; appSectionItems = []; inactiveOnlyItems = []; pauseSeparator = nil

        let trusted = Permissions.isTrusted
        let headerView = StatusHeaderView(version: Self.versionString) { [weak self] on in
            guard let self else { return }
            self.settings.enabled = on
            self.refresh()
            self.applyVisibility()
        }
        header = headerView
        let headerItem = NSMenuItem()
        headerItem.view = headerView
        menu.addItem(headerItem)

        let layout = MenuState.layout(enabled: settings.enabled, pausedUntil: settings.pausedUntil, now: Date(),
                                      accessibilityGranted: trusted, hasTargetApp: target != nil)
        if layout.showsAccessibilityWarning {
            let w = item(L("\(PermissionCopy.controlTitle) permission needed…", "\(PermissionCopy.controlTitle) izni gerekli…", "需要\(PermissionCopy.controlTitle)权限…"),
                         #selector(openAccessibility), symbol: "exclamationmark.triangle.fill", tint: .systemOrange)
            menu.addItem(w)
        }
        if #available(macOS 14, *), !CGPreflightScreenCaptureAccess(),
           PreviewPolicy.thumbnailsNeeded(switcherEnabled: settings.switcherEnabled,
                                          switcherShowsThumbnails: settings.switcherStyle == .thumbnails,
                                          previewSelected: settings.switcherPreviewSelected,
                                          placementAssist: settings.snapAssistEnabled) {
            menu.addItem(item(L("Allow window thumbnails…", "Pencere küçük resimleri için izin ver…"),
                              #selector(openScreenRecording), symbol: "rectangle.on.rectangle"))
        }

        // Window actions for the app that was in front when the menu opened.
        if let app = target, trusted {
            let name = app.localizedName ?? L("this app", "bu uygulama")
            let sep = NSMenuItem.separator()
            menu.addItem(sep); appSectionItems.append(sep)
            let titleItem = Self.sectionHeader(name)
            menu.addItem(titleItem); appSectionItems.append(titleItem)

            let hasWindow = canPlace(app.processIdentifier)
            let placeItem = NSMenuItem(title: L("Place", "Yerleştir"), action: nil, keyEquivalent: "")
            placeItem.image = Self.symbol("rectangle.split.2x1")
            placeItem.submenu = placeMenu(enabled: hasWindow)
            placeItem.isEnabled = hasWindow
            menu.addItem(placeItem); appSectionItems.append(placeItem)

            let excluded = app.bundleIdentifier.map(settings.excludedBundleIDs.contains) ?? false
            let off = item(L("Turn off in “\(name)”", "“\(name)” için kapat", "在“\(name)”中停用"), #selector(toggleExcluded),
                           on: excluded, symbol: "nosign")
            off.isEnabled = app.bundleIdentifier != nil
            menu.addItem(off); appSectionItems.append(off)
        }

        let pauseSep = NSMenuItem.separator()
        menu.addItem(pauseSep)
        pauseSeparator = pauseSep
        let pauseItem = NSMenuItem(title: L("Pause snapping and scrolling", "Yerleştirme ve kaydırmayı duraklat", "暂停贴靠和滚动"), action: nil, keyEquivalent: "")
        pauseItem.image = Self.symbol("pause.circle")
        let pauseMenu = NSMenu()
        pauseMenu.autoenablesItems = false
        pauseMenu.addItem(item(L("For 1 hour", "1 saat"), #selector(pauseOneHour)))
        pauseMenu.addItem(item(L("Until tomorrow", "Yarına kadar"), #selector(pauseUntilTomorrow)))
        pauseItem.submenu = pauseMenu
        menu.addItem(pauseItem); activeOnlyItems.append(pauseItem)
        let resume = item(L("Resume snapping and scrolling", "Yerleştirme ve kaydırmayı sürdür", "恢复贴靠和滚动"), #selector(resumeNow), symbol: "play.circle")
        resume.isEnabled = trusted
        menu.addItem(resume); inactiveOnlyItems.append(resume)

        menu.addItem(.separator())
        let prefs = item(L("Settings…", "Ayarlar…"), #selector(openSettings), symbol: "gearshape")
        prefs.keyEquivalent = ","
        menu.addItem(prefs)
        let quitItem = item(L("Quit Tunluk", "Tunluk’tan Çık"), #selector(quit), symbol: "power")
        quitItem.keyEquivalent = "q"
        menu.addItem(quitItem)

        refresh()
        applyVisibility()
    }

    /// Shows/hides the rows that depend on the on/off state; also runs live when the header switch flips.
    private func applyVisibility() {
        let l = MenuState.layout(enabled: settings.enabled, pausedUntil: settings.pausedUntil, now: Date(),
                                 accessibilityGranted: Permissions.isTrusted, hasTargetApp: target != nil)
        for i in appSectionItems { i.isHidden = !l.showsAppSection }
        for i in activeOnlyItems { i.isHidden = !l.showsPause }
        for i in inactiveOnlyItems { i.isHidden = !l.showsResume }
        pauseSeparator?.isHidden = !(l.showsPause || l.showsResume)
    }

    private static var versionString: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L("dev", "geliştirme")
    }

    private static func sectionHeader(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: title) }
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        i.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor])
        return i
    }

    // MARK: place submenu

    private static let placeEntries: [(SnapZone, String, String)] = [
        (.leftHalf, "Left half", "Sol yarı"), (.rightHalf, "Right half", "Sağ yarı"),
        (.topHalf, "Top half", "Üst yarı"), (.bottomHalf, "Bottom half", "Alt yarı"),
    ]
    private static let cornerEntries: [(SnapZone, String, String)] = [
        (.topLeft, "Top left", "Sol üst"), (.topRight, "Top right", "Sağ üst"),
        (.bottomLeft, "Bottom left", "Sol alt"), (.bottomRight, "Bottom right", "Sağ alt"),
    ]

    private func placeMenu(enabled: Bool) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        func zoneItem(_ z: SnapZone, _ en: String, _ tr: String) -> NSMenuItem {
            let i = NSMenuItem(title: L(en, tr), action: #selector(placeZone(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = z.rawValue
            i.image = Self.zoneIcon(z)
            i.isEnabled = enabled
            return i
        }
        for (z, en, tr) in Self.placeEntries { m.addItem(zoneItem(z, en, tr)) }
        let corners = NSMenuItem(title: L("Corners", "Köşeler", "四角"), action: nil, keyEquivalent: "")
        corners.image = Self.zoneIcon(.topLeft)
        let cm = NSMenu()
        cm.autoenablesItems = false
        for (z, en, tr) in Self.cornerEntries { cm.addItem(zoneItem(z, en, tr)) }
        corners.submenu = cm
        corners.isEnabled = enabled
        m.addItem(corners)
        m.addItem(.separator())
        m.addItem(zoneItem(.maximize, "Full screen", "Tam ekran"))
        m.addItem(zoneItem(.center, "Center", "Ortala"))
        return m
    }

    /// Tiny template picture of a zone: outlined screen with the zone filled.
    private static func zoneIcon(_ zone: SnapZone) -> NSImage {
        let size = NSSize(width: 16, height: 12)
        let image = NSImage(size: size, flipped: true) { _ in
            let outer = NSRect(x: 0.5, y: 0.5, width: size.width - 1, height: size.height - 1)
            NSColor.black.setStroke()
            let frame = NSBezierPath(roundedRect: outer, xRadius: 2, yRadius: 2)
            frame.lineWidth = 1
            frame.stroke()
            let u = zone.unitRect
            var inner = outer.insetBy(dx: 1.5, dy: 1.5)
            if zone == .center {   // centre shows a smaller block, not the full-size zone
                inner = NSRect(x: inner.minX + inner.width * 0.25, y: inner.minY + inner.height * 0.2,
                               width: inner.width * 0.5, height: inner.height * 0.6)
            } else {
                inner = NSRect(x: inner.minX + inner.width * u.minX, y: inner.minY + inner.height * u.minY,
                               width: inner.width * u.width, height: inner.height * u.height)
            }
            NSColor.black.setFill()
            NSBezierPath(roundedRect: inner, xRadius: 1, yRadius: 1).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: rows

    private static func symbol(_ name: String, tint: NSColor? = nil) -> NSImage? {
        var config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        if let tint { config = config.applying(.init(paletteColors: [tint])) }
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return nil }
        img.isTemplate = (tint == nil)
        return img
    }

    private func item(_ title: String, _ action: Selector?, on: Bool? = nil,
                      symbol: String? = nil, tint: NSColor? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        if let on { i.state = on ? .on : .off }
        if let symbol { i.image = Self.symbol(symbol, tint: tint) }
        return i
    }

    @objc private func openAccessibility() { PermissionHelper.shared.request(.accessibility) }
    @objc private func openScreenRecording() { PermissionHelper.shared.request(.screenRecording) }
    @objc private func openSettings() { SettingsWindowController.shared.show() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func resumeNow() { settings.enabled = true }
    @objc private func pauseOneHour() { settings.pause(until: MenuState.oneHour(from: Date())) }
    @objc private func pauseUntilTomorrow() { settings.pause(until: MenuState.nextMidnight(after: Date())) }

    @objc private func toggleExcluded() {
        guard let id = target?.bundleIdentifier else { return }
        var list = settings.excludedBundleIDs
        if let idx = list.firstIndex(of: id) { list.remove(at: idx) } else { list.append(id) }
        settings.excludedBundleIDs = list
    }

    @objc private func placeZone(_ sender: NSMenuItem) {
        guard let app = target, let raw = sender.representedObject as? String, let zone = SnapZone(rawValue: raw) else { return }
        if !place(app.processIdentifier, zone) { NSSound.beep() }
    }

    #if tunluk_dev
    /// Dev only: opens the real menu near the top-left of the main screen for ~4 s so it can be photographed.
    @MainActor static func popUpDebug() {
        let c = MenuBarController(settings: .shared, drag: DragController(settings: .shared))
        guard let menu = c.statusItem.menu, let screen = NSScreen.main else { exit(1) }
        let t = Timer(timeInterval: 4, repeats: false) { _ in menu.cancelTracking() }
        RunLoop.main.add(t, forMode: .common)
        NSApp.activate(ignoringOtherApps: true)
        let start = Date()
        menu.popUp(positioning: nil, at: NSPoint(x: 200, y: screen.frame.maxY - 60), in: nil)
        fputs("menu items=\(menu.items.count) open=\(Date().timeIntervalSince(start))\n", stderr)
        withExtendedLifetime(c) { exit(0) }
    }
    #endif
}

/// Menu header: logo, name, status line and the on/off switch. Transparent so the menu's vibrancy shows through.
final class StatusHeaderView: NSView {
    private let version: String
    private let onToggle: (Bool) -> Void
    private let logo = NSImageView()
    private let name = NSTextField(labelWithString: "Tunluk")
    private let sub = NSTextField(labelWithString: "")
    private let toggle = NSSwitch()

    init(version: String, onToggle: @escaping (Bool) -> Void) {
        self.version = version
        self.onToggle = onToggle
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 52))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        logo.image = NSApp.applicationIconImage
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.frame = NSRect(x: 16, y: 12, width: 28, height: 28)
        logo.setAccessibilityElement(false)
        addSubview(logo)

        name.font = BrandFont.nativeWordmark(14)
        name.textColor = .labelColor
        name.frame = NSRect(x: 52, y: 27, width: 320 - 52 - 16 - 38 - 8, height: 18)
        addSubview(name)

        sub.font = .systemFont(ofSize: 11.5)
        sub.lineBreakMode = .byTruncatingTail
        sub.frame = NSRect(x: 52, y: 9, width: 320 - 52 - 16 - 38 - 8, height: 16)
        addSubview(sub)

        toggle.frame = NSRect(x: 320 - 16 - 38, y: 15, width: 38, height: 22)
        toggle.autoresizingMask = [.minXMargin]
        toggle.target = self
        toggle.action = #selector(flipped)
        toggle.setAccessibilityLabel(L("Enable snapping and allow scrolling", "Yerleştirmeyi aç ve kaydırmaya izin ver", "启用贴靠并允许滚动"))
        addSubview(toggle)

        update(status: MenuState.status(enabled: Settings.shared.enabled, pausedUntil: Settings.shared.pausedUntil, now: Date()),
               trusted: Permissions.isTrusted)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func flipped() { onToggle(toggle.state == .on) }

    func update(status: TunlukStatus, trusted: Bool) {
        let active = status == .active
        toggle.state = active ? .on : .off
        toggle.isEnabled = trusted
        toggle.setAccessibilityValue(active ? L("On", "Açık") : L("Off", "Kapalı"))
        logo.alphaValue = active ? 1 : 0.45

        let font = NSFont.systemFont(ofSize: 11.5)
        let secondary: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        func dot(_ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: "●", attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: color,
                                                         .baselineOffset: 0.5])
        }
        let text = NSMutableAttributedString()
        if !trusted {
            text.append(dot(.systemOrange))
            text.append(NSAttributedString(string: " " + L("Permission needed", "İzin gerekli", "需要权限"), attributes: secondary))
        } else {
        switch status {
        case .active:
            text.append(NSAttributedString(string: "\(version) · ", attributes: secondary))
            text.append(dot(.systemGreen))
            text.append(NSAttributedString(string: " " + L("On", "Açık"), attributes: secondary))
        case .paused(let until):
            let f = DateFormatter()
            f.dateStyle = .none; f.timeStyle = .short
            f.locale = Locale(identifier: AppLanguage.current == .zhHans ? "zh_CN" : (AppLanguage.current == .tr ? "tr_TR" : "en_US"))
            let time = f.string(from: until)
            let minute = Calendar.current.component(.minute, from: until)
            let hour = Calendar.current.component(.hour, from: until)
            let midnight = hour == 0 && minute == 0
            let untilText = L(midnight ? "until midnight" : "until \(time)",
                              MenuState.turkishUntilPhrase(time: time, hour: hour, minute: minute),
                              midnight ? "至午夜" : "至 \(time)")
            text.append(dot(.systemOrange))
            text.append(NSAttributedString(string: " " + L("Paused", "Duraklatıldı") + " · " + untilText, attributes: secondary))
        case .disabled:
            text.append(dot(.tertiaryLabelColor))
            text.append(NSAttributedString(string: " " + L("Off", "Kapalı"), attributes: secondary))
        }
        }
        sub.attributedStringValue = text
        setAccessibilityLabel("Tunluk, " + text.string.replacingOccurrences(of: "●", with: "").trimmingCharacters(in: .whitespaces))
    }
}


extension Notification.Name {
    static let placementActivityChanged = Notification.Name("Tunluk.placementActivityChanged")
}
