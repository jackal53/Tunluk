import AppKit

final class MenuBarController: NSObject, NSMenuDelegate {
    private let settings: Settings
    private let drag: DragController
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    init(settings: Settings, drag: DragController) {
        self.settings = settings
        self.drag = drag
        super.init()
        statusItem.button?.image = Self.logoImage()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        // "enabled" can also be flipped from the Settings window; keep the dimmed icon in sync.
        UserDefaults.standard.addObserver(self, forKeyPath: "enabled", options: [], context: nil)
    }

    deinit { UserDefaults.standard.removeObserver(self, forKeyPath: "enabled") }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if keyPath == "enabled" { DispatchQueue.main.async { [weak self] in self?.refresh() } }
        else { super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context) }
    }

    /// Menu-bar glyph derived from the Tunluk logo: the four window panes of the 700-pt logo
    /// grid (horizontal divider y 230–330, upper divider x 446–546, lower divider x 300–400),
    /// clipped to the logo's rounded square. Drawn as a vector template image.
    private static func logoImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let inset: CGFloat = 1, s: CGFloat = 16 / 700
            func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
                NSRect(x: inset + x * s, y: inset + y * s, width: w * s, height: h * s)
            }
            NSBezierPath(roundedRect: r(0, 0, 700, 700), xRadius: 170 * s, yRadius: 170 * s).addClip()
            NSColor.black.setFill()
            for pane in [r(0, 0, 446, 230), r(546, 0, 154, 230), r(0, 330, 300, 370), r(400, 330, 300, 370)] {
                NSBezierPath(roundedRect: pane, xRadius: 60 * s, yRadius: 60 * s).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = L("Tunluk", "Tunluk")
        return image
    }

    func refresh() {
        statusItem.button?.appearsDisabled = !settings.enabled || !Permissions.isTrusted
    }

    // Rebuilt on open: always current, costs nothing while closed.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let brand = L("Tunluk", "Tunluk")
        let title = NSMenuItem(title: brand, action: nil, keyEquivalent: "")
        let brandedTitle = NSMutableAttributedString(string: title.title)
        brandedTitle.addAttribute(.font, value: BrandFont.nativeWordmark(13), range: NSRange(location: 0, length: brand.utf16.count))
        title.attributedTitle = brandedTitle
        title.isEnabled = false
        title.image = Self.logoImage()
        menu.addItem(title)

        if !Permissions.isTrusted {
            menu.addItem(item(L("Needs Accessibility permission", "Erişilebilirlik izni gerekli"),
                              #selector(openAccessibility), symbol: "exclamationmark.circle"))
        }
        if !CGPreflightScreenCaptureAccess() {
            menu.addItem(item(L("Allow window thumbnails…", "Pencere küçük resimleri için izin ver…"),
                              #selector(openScreenRecording), symbol: "rectangle.on.rectangle"))
        }
        let enableItem = item(L("Enable Tunluk", "Tunluk’u Etkinleştir"), #selector(toggleEnabled),
                          on: settings.enabled)
        enableItem.isEnabled = Permissions.isTrusted
        menu.addItem(enableItem)
        menu.addItem(.separator())
        let prefs = item(L("Settings…", "Ayarlar…"), #selector(openSettings))
        menu.addItem(prefs)
        menu.addItem(item(L("About Tunluk", "Tunluk Hakkında"), #selector(openAbout)))
        menu.addItem(.separator())
        let quitItem = item(L("Quit Tunluk", "Tunluk’tan Çık"), #selector(quit))
        quitItem.keyEquivalent = "q"
        menu.addItem(quitItem)
    }

    private func item(_ title: String, _ action: Selector?, on: Bool? = nil,
                      symbol: String? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        if let on { i.state = on ? .on : .off }
        if let symbol {
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            i.image?.isTemplate = true
        }
        return i
    }

    @objc private func openAccessibility() { PermissionHelper.shared.request(.accessibility) }
    @objc private func openScreenRecording() { PermissionHelper.shared.request(.screenRecording) }
    @objc private func toggleEnabled() { settings.enabled.toggle() }
    @objc private func openSettings() { SettingsWindowController.shared.show() }
    @objc private func quit() { NSApp.terminate(nil) }

    /// Standard macOS About panel: icon, name and version come from the bundle.
    @objc private func openAbout() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let credits = NSAttributedString(
            string: L("Made by Ali K.\nDrag to snap.", "Ali K. tarafından yapıldı.\nSürükleyerek yerleştir."),
            attributes: [.font: BrandFont.nativeText(NSFont.smallSystemFontSize),
                         .foregroundColor: NSColor.secondaryLabelColor,
                         .paragraphStyle: style])
        NSApp.activate(ignoringOtherApps: true)   // menu bar apps open it behind otherwise
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .version: ""])   // hide the build number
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
