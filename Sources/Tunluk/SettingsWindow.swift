import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreGraphics

// MARK: - Window controller

final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView())
            let w = NSWindow(contentViewController: hosting)
            w.appearance = NSAppearance(named: .darkAqua)
            w.title = L("Tunluk Settings", "Tunluk Ayarları")
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 720, height: 520))
            w.center()
            NotificationCenter.default.addObserver(forName: .appLanguageChanged, object: nil, queue: .main) { [weak w] _ in
                w?.title = L("Tunluk Settings", "Tunluk Ayarları")
            }
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

extension SettingsWindowController {
#if tunluk_dev
    @MainActor static func renderDebug(to directory: String) {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for page in SettingsPage.allCases {
                let hosting = NSHostingView(rootView: SettingsView(initialPage: page, contentHeight: 1100))
                // Taller than the real window and not clamped to the screen, so the whole page can be checked.
                let frame = NSRect(x: 0, y: 0, width: 720, height: 1100)
                let window = NSWindow(contentRect: frame, styleMask: [.borderless],
                                      backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = hosting
                hosting.frame = frame
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                hosting.layoutSubtreeIfNeeded()
                hosting.displayIfNeeded()
                guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                    print("settings render failed: \(page.title)")
                    window.orderOut(nil)
                    continue
                }
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]) else {
                    print("settings PNG failed: \(page.title)")
                    window.orderOut(nil)
                    continue
                }
                let url = folder.appendingPathComponent("settings-\(page.rawValue + 1)-\(page.fileName).png")
                try data.write(to: url, options: .atomic)
                print("settings render written: \(url.path)")
                window.orderOut(nil)
            }
        } catch {
            print("settings render failed: \(error.localizedDescription)")
        }
    }
#endif
}

// MARK: - View model (writes through to Settings.shared)

final class SettingsViewModel: ObservableObject {
    private let s = Settings.shared

    private var refreshing = false
    @Published var enabled: Bool { didSet { if !refreshing && oldValue != enabled { s.enabled = enabled } } }
    @Published var triggerDistance: Double { didSet { if !refreshing && oldValue != triggerDistance { s.triggerDistance = triggerDistance } } }
    @Published var restoreOnDrag: Bool { didSet { if !refreshing && oldValue != restoreOnDrag { s.restoreOnDrag = restoreOnDrag } } }
    @Published var bottomEdgeSnaps: Bool { didSet { if !refreshing && oldValue != bottomEdgeSnaps { s.bottomEdgeSnaps = bottomEdgeSnaps } } }
    @Published var gap: Double { didSet { if !refreshing && oldValue != gap { s.gap = gap } } }
    @Published var adaptive: Bool { didSet { if !refreshing && oldValue != adaptive { s.adaptive = adaptive } } }
    @Published var middleScrollEnabled: Bool { didSet { if !refreshing && oldValue != middleScrollEnabled { s.middleScrollEnabled = middleScrollEnabled } } }
    @Published var middleScrollSpeed: Double { didSet { if !refreshing && oldValue != middleScrollSpeed { s.middleScrollSpeed = middleScrollSpeed } } }
    @Published var middleScrollApps: [String] { didSet { if !refreshing && oldValue != middleScrollApps { s.middleScrollApps = middleScrollApps } } }
    @Published var middleScrollNeverApps: [String] { didSet { if !refreshing && oldValue != middleScrollNeverApps { s.middleScrollNeverApps = middleScrollNeverApps } } }
    @Published var excluded: [String] { didSet { if !refreshing && oldValue != excluded { s.excludedBundleIDs = excluded } } }
    @Published var snapBarEnabled: Bool { didSet { if !refreshing && oldValue != snapBarEnabled { s.snapBarEnabled = snapBarEnabled } } }
    @Published var snapAssistEnabled: Bool { didSet { if !refreshing && oldValue != snapAssistEnabled { s.snapAssistEnabled = snapAssistEnabled } } }
    @Published var keyboardTiling: Bool { didSet { if !refreshing && oldValue != keyboardTiling { s.keyboardTiling = keyboardTiling } } }
    @Published var fillRemaining: Bool { didSet { if !refreshing && oldValue != fillRemaining { s.fillRemaining = fillRemaining } } }
    @Published var stickyDisplayEdge: Bool { didSet { if !refreshing && oldValue != stickyDisplayEdge { s.stickyDisplayEdge = stickyDisplayEdge } } }
    @Published var linkedResize: Bool { didSet { if !refreshing && oldValue != linkedResize { s.linkedResize = linkedResize } } }
    @Published var hapticEnabled: Bool { didSet { if !refreshing && oldValue != hapticEnabled { s.hapticEnabled = hapticEnabled } } }
    @Published var hapticPattern: Int { didSet { if !refreshing && oldValue != hapticPattern { s.hapticPattern = hapticPattern } } }
    @Published var switcherEnabled: Bool { didSet { if !refreshing && oldValue != switcherEnabled { s.switcherEnabled = switcherEnabled } } }
    @Published var switcherShortcut: SwitcherShortcut { didSet { if !refreshing && oldValue != switcherShortcut { s.switcherShortcut = switcherShortcut } } }
    @Published var switcherStyle: SwitcherStyle { didSet { if !refreshing && oldValue != switcherStyle { s.switcherStyle = switcherStyle } } }
    @Published var switcherShowMinimized: Bool { didSet { if !refreshing && oldValue != switcherShowMinimized { s.switcherShowMinimized = switcherShowMinimized } } }
    @Published var switcherShowHidden: Bool { didSet { if !refreshing && oldValue != switcherShowHidden { s.switcherShowHidden = switcherShowHidden } } }
    @Published var switcherShowOtherSpaces: Bool { didSet { if !refreshing && oldValue != switcherShowOtherSpaces { s.switcherShowOtherSpaces = switcherShowOtherSpaces } } }
    @Published var switcherShowBadges: Bool { didSet { if !refreshing && oldValue != switcherShowBadges { s.switcherShowBadges = switcherShowBadges } } }
    @Published var switcherSize: SwitcherSize { didSet { if !refreshing && oldValue != switcherSize { s.switcherSize = switcherSize } } }
    @Published var switcherScreens: SwitcherScreens { didSet { if !refreshing && oldValue != switcherScreens { s.switcherScreens = switcherScreens } } }
    @Published var switcherPreviewSelected: Bool { didSet { if !refreshing && oldValue != switcherPreviewSelected { s.switcherPreviewSelected = switcherPreviewSelected } } }
    @Published var switcherTapFailed = WindowSwitcher.commandTabTapFailed
    @Published var screenRecordingAllowed: Bool

    @Published var launchAtLogin: Bool
    @Published var loginError: String?
    @Published var trusted: Bool
    @Published var tilingConflict: Bool
    @Published var tiledMargins: Bool
    @Published var tiledMarginsCustomized: Bool
    /// Slider position in points. macOS does not expose its own default, so with no
    /// override the slider just starts at a middle value and the label says L("Default", "Varsayılan").
    @Published var cornerRadiusValue: Double
    @Published var cornerRadiusCustomized: Bool
    @Published var draggingRadius = false
    private static let sliderStartRadius = 16.0
    @Published var appearanceError: String?
    @Published var appearanceNotice: String?

    init() {
        let s = Settings.shared
        enabled = s.enabled
        triggerDistance = s.triggerDistance
        restoreOnDrag = s.restoreOnDrag
        bottomEdgeSnaps = s.bottomEdgeSnaps
        gap = s.gap
        adaptive = s.adaptive
        middleScrollEnabled = s.middleScrollEnabled
        middleScrollSpeed = s.middleScrollSpeed
        middleScrollApps = s.middleScrollApps
        middleScrollNeverApps = s.middleScrollNeverApps
        excluded = s.excludedBundleIDs
        snapAssistEnabled = s.snapAssistEnabled
        fillRemaining = s.fillRemaining
        keyboardTiling = s.keyboardTiling
        snapBarEnabled = s.snapBarEnabled
        linkedResize = s.linkedResize
        stickyDisplayEdge = s.stickyDisplayEdge
        hapticEnabled = s.hapticEnabled
        hapticPattern = s.hapticPattern
        switcherEnabled = s.switcherEnabled
        switcherShortcut = s.switcherShortcut
        switcherStyle = s.switcherStyle
        switcherPreviewSelected = s.switcherPreviewSelected
        switcherShowMinimized = s.switcherShowMinimized
        switcherShowHidden = s.switcherShowHidden
        switcherShowOtherSpaces = s.switcherShowOtherSpaces
        switcherShowBadges = s.switcherShowBadges
        switcherSize = s.switcherSize
        switcherScreens = s.switcherScreens
        screenRecordingAllowed = CGPreflightScreenCaptureAccess()
        launchAtLogin = LoginItem.isEnabled
        trusted = Permissions.isTrusted
        screenRecordingAllowed = CGPreflightScreenCaptureAccess()
        tilingConflict = NativeTiling.edgeTilingProbablyOn
        let margins = SystemWindowAppearance.tiledMargins
        tiledMargins = margins ?? false   // a missing key means no margins on this macOS
        tiledMarginsCustomized = (margins ?? false) != SystemWindowAppearance.defaultTiledMargins
        let radius = SystemWindowAppearance.cornerRadius
        cornerRadiusValue = radius ?? Self.sliderStartRadius
        cornerRadiusCustomized = radius != nil
    }

    func refreshStatus() {
        refreshing = true
        defer { refreshing = false }
        if enabled != s.enabled { enabled = s.enabled }
        let distance = s.triggerDistance
        if triggerDistance != distance { triggerDistance = distance }
        if restoreOnDrag != s.restoreOnDrag { restoreOnDrag = s.restoreOnDrag }
        if bottomEdgeSnaps != s.bottomEdgeSnaps { bottomEdgeSnaps = s.bottomEdgeSnaps }
        if gap != s.gap { gap = s.gap }
        if adaptive != s.adaptive { adaptive = s.adaptive }
        if middleScrollEnabled != s.middleScrollEnabled { middleScrollEnabled = s.middleScrollEnabled }
        if middleScrollSpeed != s.middleScrollSpeed { middleScrollSpeed = s.middleScrollSpeed }
        if middleScrollApps != s.middleScrollApps { middleScrollApps = s.middleScrollApps }
        if middleScrollNeverApps != s.middleScrollNeverApps { middleScrollNeverApps = s.middleScrollNeverApps }
        if excluded != s.excludedBundleIDs { excluded = s.excludedBundleIDs }
        if snapBarEnabled != s.snapBarEnabled { snapBarEnabled = s.snapBarEnabled }
        if snapAssistEnabled != s.snapAssistEnabled { snapAssistEnabled = s.snapAssistEnabled }
        if fillRemaining != s.fillRemaining { fillRemaining = s.fillRemaining }
        if keyboardTiling != s.keyboardTiling { keyboardTiling = s.keyboardTiling }
        if linkedResize != s.linkedResize { linkedResize = s.linkedResize }
        if stickyDisplayEdge != s.stickyDisplayEdge { stickyDisplayEdge = s.stickyDisplayEdge }
        if hapticEnabled != s.hapticEnabled { hapticEnabled = s.hapticEnabled }
        if hapticPattern != s.hapticPattern { hapticPattern = s.hapticPattern }
        if switcherEnabled != s.switcherEnabled { switcherEnabled = s.switcherEnabled }
        if switcherShortcut != s.switcherShortcut { switcherShortcut = s.switcherShortcut }
        if switcherStyle != s.switcherStyle { switcherStyle = s.switcherStyle }
        if switcherPreviewSelected != s.switcherPreviewSelected { switcherPreviewSelected = s.switcherPreviewSelected }
        if switcherShowMinimized != s.switcherShowMinimized { switcherShowMinimized = s.switcherShowMinimized }
        if switcherShowHidden != s.switcherShowHidden { switcherShowHidden = s.switcherShowHidden }
        if switcherShowOtherSpaces != s.switcherShowOtherSpaces { switcherShowOtherSpaces = s.switcherShowOtherSpaces }
        if switcherShowBadges != s.switcherShowBadges { switcherShowBadges = s.switcherShowBadges }
        if switcherSize != s.switcherSize { switcherSize = s.switcherSize }
        if switcherScreens != s.switcherScreens { switcherScreens = s.switcherScreens }
        let recording = CGPreflightScreenCaptureAccess()
        if screenRecordingAllowed != recording { screenRecordingAllowed = recording }
        switcherTapFailed = WindowSwitcher.commandTabTapFailed
        trusted = Permissions.isTrusted
        tilingConflict = NativeTiling.edgeTilingProbablyOn
        launchAtLogin = LoginItem.isEnabled
        refreshAppearance()
    }

    private func refreshAppearance() {
        let margins = SystemWindowAppearance.tiledMargins
        tiledMargins = margins ?? false   // a missing key means no margins on this macOS
        tiledMarginsCustomized = (margins ?? false) != SystemWindowAppearance.defaultTiledMargins
        let radius = SystemWindowAppearance.cornerRadius
        cornerRadiusValue = radius ?? Self.sliderStartRadius
        cornerRadiusCustomized = radius != nil
    }

    func setTiledMargins(_ on: Bool) {
        do {
            try SystemWindowAppearance.setTiledMargins(on)
            appearanceError = nil
            appearanceNotice = L("Check the change in newly tiled windows.", "Yeni döşenen pencerelerde değişikliği kontrol et.")
        } catch { appearanceError = error.localizedDescription }
        refreshAppearance()
    }

    func resetTiledMargins() {
        do {
            try SystemWindowAppearance.resetTiledMargins()
            appearanceError = nil
            appearanceNotice = L("Tiling margins reset to the macOS default.", "Döşeme boşluğu macOS varsayılanına döndü.")
        } catch { appearanceError = error.localizedDescription }
        refreshAppearance()
    }

    /// Called when the slider is released (not on every step: each write touches global prefs).
    func applyCornerRadius() {
        do {
            try SystemWindowAppearance.setCornerRadius(max(0.01, cornerRadiusValue.rounded()))
            appearanceError = nil
            appearanceNotice = L("You may need to reopen affected apps to see the change.", "Görünümü görmek için etkilenen uygulamaları kapatıp yeniden açman gerekebilir.")
        } catch { appearanceError = error.localizedDescription }
        refreshAppearance()
    }

    func resetCornerRadius() {
        do {
            try SystemWindowAppearance.setCornerRadius(nil)
            appearanceError = nil
            appearanceNotice = L("Corners reset to the macOS default. You may need to reopen affected apps.", "Köşeler macOS varsayılanına döndü. Etkilenen uygulamaları yeniden açman gerekebilir.")
        } catch { appearanceError = error.localizedDescription }
        refreshAppearance()
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
            loginError = nil
        } catch {
            loginError = L("\(error.localizedDescription) (Run the app from /Applications.)", "\(error.localizedDescription) (Uygulama /Applications içinden .app olarak çalışmalı.)")
        }
        launchAtLogin = LoginItem.isEnabled
    }

    func addApp() {
        let panel = NSOpenPanel()
        panel.title = L("Choose an app to exclude", "Hariç tutulacak uygulamayı seç")
        panel.prompt = L("Add", "Ekle")
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let id = Bundle(url: url)?.bundleIdentifier else { return }
        if !excluded.contains(id) { excluded.append(id) }
    }

    func addScrollApp(never: Bool = false) {
        let panel = NSOpenPanel()
        panel.title = L("Choose an app to scroll in", "Kaydırma yapılacak uygulamayı seç")
        panel.prompt = L("Add", "Ekle")
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let id = Bundle(url: url)?.bundleIdentifier else { return }
        if never {
            middleScrollApps.removeAll { $0 == id }
            if !middleScrollNeverApps.contains(id) { middleScrollNeverApps.append(id) }
        } else {
            middleScrollNeverApps.removeAll { $0 == id }
            if !middleScrollApps.contains(id) { middleScrollApps.append(id) }
        }
    }

    func remove(_ id: String) {
        excluded.removeAll { $0 == id }
    }

    func requestScreenRecording() {
        PermissionHelper.shared.request(.screenRecording)
        screenRecordingAllowed = CGPreflightScreenCaptureAccess()
    }

    static func displayName(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }
}

// MARK: - View

enum SettingsPage: Int, CaseIterable, Identifiable {
    case general, snap, switcher, appearance, excluded, about

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .general: return L("General", "Genel")
        case .snap: return L("Snapping", "Yerleştirme")
        case .switcher: return L("Window Switcher", "Pencere Değiştirici")
        case .appearance: return L("Appearance", "Görünüm")
        case .excluded: return L("Excluded Apps", "Hariç Uygulamalar")
        case .about: return L("About", "Hakkında")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .snap: return "rectangle.3.group.fill"
        case .switcher: return "square.on.square.fill"
        case .appearance: return "paintbrush.fill"
        case .excluded: return "app.badge.fill"
        case .about: return "info.circle.fill"
        }
    }

    var fileName: String {
        switch self {
        case .general: return "genel"
        case .snap: return "yerlestirme"
        case .switcher: return "pencere-degistirici"
        case .appearance: return "gorunum"
        case .excluded: return "haric-uygulamalar"
        case .about: return "hakkinda"
        }
    }
}

private final class SettingsNavigation: ObservableObject {
    @Published var selection: SettingsPage

    init(selection: SettingsPage) { self.selection = selection }
}

struct SettingsView: View {
    @AppStorage("appLanguage") private var language = AppLanguage.en.rawValue
    @StateObject private var vm = SettingsViewModel()
    @StateObject private var navigation: SettingsNavigation
    @FocusState private var focusedPage: SettingsPage?

    /// 520 in the real window; the dev-only renderer passes a taller value to show whole pages.
    private let contentHeight: CGFloat

    init(initialPage: SettingsPage = .general, contentHeight: CGFloat = 520) {
        self.contentHeight = contentHeight
        _navigation = StateObject(wrappedValue: SettingsNavigation(selection: initialPage))
    }

    private var radiusLabel: String {
        vm.cornerRadiusValue < 1 ? L("Square corners", "Keskin köşeler") : L("\(Int(vm.cornerRadiusValue.rounded())) pt", "\(Int(vm.cornerRadiusValue.rounded())) pt")
    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L("dev", "geliştirme")
    }

    private var appLogo: NSImage? { Self.cachedLogo }
    private static let cachedLogo: NSImage? = {
        let bundled = Bundle.main.url(forResource: "Logo", withExtension: "png")
        let source = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/icon/tunluk-icon.png")
        return (bundled ?? (FileManager.default.fileExists(atPath: source.path) ? source : nil))
            .flatMap(NSImage.init(contentsOf:))
    }()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
        }
        .id(language)
        .preferredColorScheme(.dark)
        .tint(settingsSilver)
        .toggleStyle(TrailingSwitchStyle())
        .grayscale(1)
        .font(BrandFont.text(13))
        .frame(width: 720, height: contentHeight)
        .onAppear { vm.refreshStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if (note.object as? NSWindow)?.title == L("Tunluk Settings", "Tunluk Ayarları") { vm.refreshStatus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            vm.refreshStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: .switcherTapStatusChanged)) { _ in
            vm.switcherTapFailed = WindowSwitcher.commandTabTapFailed
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                LineArtLogo()
                    .frame(width: 34, height: 34)
                    .padding(2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("Tunluk", "Tunluk")).font(BrandFont.wordmark(13))
                    Text(L("Version \(version)", "Sürüm \(version)")).font(BrandFont.text(10)).foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 22)

            VStack(spacing: 3) {
                ForEach(SettingsPage.allCases) { page in
                    let selected = navigation.selection == page
                    Button {
                        navigation.selection = page
                        focusedPage = page
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: page.symbol)
                                .foregroundStyle(settingsSilver)
                                .frame(width: 21)
                                .accessibilityHidden(true)
                            Text(page.title)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(selected ? 0.10 : 0)))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(settingsSilver.opacity(selected ? 0.35 : 0), lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focused($focusedPage, equals: page)
                    .onMoveCommand { direction in
                        let step: Int
                        switch direction {
                        case .up: step = -1
                        case .down: step = 1
                        default: return
                        }
                        guard let next = SettingsPage(rawValue: page.rawValue + step) else { return }
                        navigation.selection = next
                        focusedPage = next
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 8)
            Spacer()
        }
        .frame(width: 196)
        .background(Color(white: 0.08))
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(navigation.selection.title)
                .font(BrandFont.text(25, .semibold))
                .padding(.horizontal, 22)
                .padding(.top, 24)
                .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch navigation.selection {
                    case .general: generalSection
                    case .snap: snapSection
                    case .switcher: switcherSection
                    case .appearance:
                        if #available(macOS 15, *) {
                            appearanceSection
                        } else {
                            SettingsCard { note(L("These settings require macOS 15 or later.", "Bu ayarlar macOS 15 veya daha yenisinde kullanılabilir.")) }
                        }
                    case .excluded: excludedSection
                    case .about:
                        SettingsCard {
                            VStack(spacing: 10) {
                                Image(nsImage: appLogo ?? NSApp.applicationIconImage)
                                    .resizable().scaledToFit().frame(width: 88, height: 88)
                                Text(L("Tunluk", "Tunluk")).font(BrandFont.wordmark(22))
                                Text(L("Version \(version)", "Sürüm \(version)")).foregroundColor(.secondary)
                                Text(L("Drag windows to a screen edge to snap them into place.", "Pencereleri ekran kenarına sürükleyerek yerleştir."))
                                    .multilineTextAlignment(.center).foregroundColor(.secondary)
                                Text(L("Made by JK.", "JK tarafından yapıldı.")).font(BrandFont.text(10)).foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                        }
                        SettingsCard {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(L("Uninstall Tunluk", "Tunluk’u kaldır"))
                                    Text(L("Removes the app, settings, cache, login item and permissions. Files go to the Trash.", "Uygulamayı, ayarlarını, önbelleğini, girişte açılma kaydını ve izinlerini kaldırır. Dosyalar Çöp Sepeti’ne gider."))
                                        .font(BrandFont.text(10)).foregroundColor(.secondary)
                                }
                                Spacer(minLength: 12)
                                Button(L("Uninstall…", "Kaldır…"), role: .destructive) { Uninstaller.confirmAndRun() }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 22)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(white: 0.06))
    }

    private func permissionCard(title: String, allowed: Bool, actionTitle: String,
                                action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: allowed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundColor(settingsSilver)
                .font(BrandFont.text(17))
            Text(title)
            Spacer(minLength: 8)
            if !allowed { Button(actionTitle, action: action).buttonStyle(SettingsPrimaryButton()) }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var appearanceSection: some View {
        SettingsCard {
            HStack {
                Toggle(L("macOS tiling margins", "macOS döşeme kenar boşlukları"), isOn: Binding(
                    get: { vm.tiledMargins },
                    set: { vm.setTiledMargins($0) }
                ))
                Spacer()
                Button(L("Restore default", "Varsayılana dön")) { vm.resetTiledMargins() }
                    .buttonStyle(SettingsRestoreButton())
                    .disabled(!vm.tiledMarginsCustomized)
            }
            note(L("Applies to macOS tiling. Tunluk has its own window gap setting.", "macOS’in kendi döşeme düzeni içindir; Tunluk’un pencere boşluğundan ayrıdır."))

            if #available(macOS 26, *) {
                HStack(spacing: 10) {
                    Text(L("Window corner radius", "Pencere köşe yuvarlaklığı"))
                    Spacer()
                    Text(vm.cornerRadiusCustomized || vm.draggingRadius ? radiusLabel : L("Default", "Varsayılan"))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                    Button(L("Restore default", "Varsayılana dön")) { vm.resetCornerRadius() }
                        .buttonStyle(SettingsRestoreButton())
                        .disabled(!vm.cornerRadiusCustomized)
                }
                HStack(spacing: 16) {
                    // Continuous (no ticks); the value is rounded to whole points when applied.
                    Slider(value: $vm.cornerRadiusValue, in: 0...40, onEditingChanged: { editing in
                        vm.draggingRadius = editing
                        if !editing { vm.applyCornerRadius() }
                    })
                    // Live preview: a corner drawn with the chosen radius, 1 pt = 1 pt.
                    RoundedRectangle(cornerRadius: vm.cornerRadiusValue.rounded(), style: .continuous)
                        .fill(settingsSilver.opacity(0.18))
                        .overlay(
                            RoundedRectangle(cornerRadius: vm.cornerRadiusValue.rounded(), style: .continuous)
                                .stroke(settingsSilver.opacity(0.8), lineWidth: 1.5)
                        )
                        .frame(width: 72, height: 52)
                        .opacity(vm.cornerRadiusCustomized || vm.draggingRadius ? 1 : 0.4)
                }
                note(L("Experimental macOS setting. macOS does not report its default value, so the preview stays dimmed until you set a radius. Support varies by app and macOS version. Some apps need to be reopened.", "Deneysel macOS ayarıdır. macOS kendi varsayılan değerini göstermez; bu yüzden ayar yapılmadığında \"Varsayılan\" yazar ve önizleme soluk kalır. Her uygulamada veya macOS sürümünde çalışmayabilir; bazı uygulamaları yeniden açmak gerekir."))
            }

            if let error = vm.appearanceError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(BrandFont.text(10))
                    .foregroundColor(settingsSilver)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let notice = vm.appearanceNotice {
                note(notice)
            }
        } header: {
            Text(L("macOS window appearance", "macOS pencere görünümü"))
        } footer: {
            note(L("These settings change macOS preferences for your account.", "Bu ayarlar kullanıcı hesabındaki macOS tercihlerini değiştirir."))
        }
    }

    private var switcherSection: some View {
        SettingsCard {
            Toggle(L("Enable window switcher", "Pencere değiştiriciyi etkinleştir"), isOn: $vm.switcherEnabled)
            if vm.switcherEnabled {
                SwitcherSettingsPreview(size: vm.switcherSize)
                Picker(L("Shortcut", "Kısayol"), selection: $vm.switcherShortcut) {
                    ForEach(SwitcherShortcut.allCases, id: \.rawValue) { shortcut in
                        Text(shortcut.title).tag(shortcut)
                    }
                }
                Picker(L("Appearance", "Görünüm"), selection: $vm.switcherStyle) {
                    ForEach(SwitcherStyle.allCases, id: \.rawValue) { style in
                        Text(style.title).tag(style)
                    }
                }
                Picker(L("Size", "Boyut"), selection: $vm.switcherSize) {
                    ForEach(SwitcherSize.allCases, id: \.rawValue) { size in
                        Text(size.title).tag(size)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(vm.switcherStyle != .thumbnails)
                Picker(L("Visible windows", "Gösterilen pencereler"), selection: $vm.switcherScreens) {
                    ForEach(SwitcherScreens.allCases, id: \.rawValue) { option in
                        Text(option.title).tag(option)
                    }
                }
                Toggle(L("Show minimized windows", "Küçültülmüş pencereleri göster"), isOn: $vm.switcherShowMinimized)
                Toggle(L("Show hidden apps", "Gizlenmiş uygulamaları göster"), isOn: $vm.switcherShowHidden)
                Toggle(L("Show windows on other desktops", "Başka masaüstündeki pencereleri göster"), isOn: $vm.switcherShowOtherSpaces)
                Toggle(L("Show status badges (Minimized, Hidden, Other desktop)", "Durum etiketleri (Küçültüldü, Gizli, Başka masaüstü)"), isOn: $vm.switcherShowBadges)
                Toggle(L("Enlarge selected window preview", "Seçili pencere önizlemesini büyüt"), isOn: $vm.switcherPreviewSelected)
                note(L("As you press Tab, the selected window’s preview expands in place. The background may appear blurred.", "Açıkken Tab ile gezerken seçili pencerenin görüntüsü yerinde büyütülür; arka plan bulanık görünebilir."))
                if vm.switcherShortcut == .commandTab {
                    note(L("While Tunluk is running, this shortcut opens Tunluk’s switcher instead of the macOS app switcher.", "Bu seçenekte Tunluk çalışırken macOS’in kendi uygulama değiştiricisi bu tuşla açılmaz."))
                    if vm.switcherTapFailed {
                        Label(L("The selected shortcut requires Accessibility permission. The shortcut may be unavailable until you grant it.", "Seçili kısayol için Erişilebilirlik izni gerekir. İzin verene kadar kısayol çalışmayabilir."),
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundColor(settingsSilver)
                    }
                }
                permissionCard(title: L("Window thumbnails (Screen Recording)", "Pencere küçük resimleri (Ekran Kaydı)"),
                               allowed: vm.screenRecordingAllowed, actionTitle: L("Open Settings", "Ayarları Aç")) {
                    vm.requestScreenRecording()
                }
                note(L("Without permission, the switcher shows app icons. Screen Recording enables thumbnails.", "İzin olmadan uygulama simgeleri gösterilir; küçük resimler için Ekran Kaydı izni gerekir."))
            }
        } footer: {
            if vm.switcherEnabled {
                note(L("Hold the shortcut and press Tab to select a window. Release to switch. Space opens search, Return switches, and Esc cancels.", "Kısayolu basılı tutup Tab ile seç; bırakınca pencereye geç. Boşluk aramayı açar; Enter geçiş, Esc iptal eder."))
            }
        }
    }

    @ViewBuilder
    private func scrollAppList(_ title: String, _ list: ReferenceWritableKeyPath<SettingsViewModel, [String]>, never: Bool) -> some View {
        Text(title).font(BrandFont.text(11)).foregroundColor(.secondary)
        ForEach(vm[keyPath: list], id: \.self) { id in
            HStack {
                Text(SettingsViewModel.displayName(for: id))
                Spacer()
                Button { vm[keyPath: list].removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help(L("Remove from list", "Listeden kaldır"))
                    .accessibilityLabel(L("Remove \(SettingsViewModel.displayName(for: id))", "\(SettingsViewModel.displayName(for: id)) uygulamasını kaldır"))
            }
        }
        Button(L("Add App…", "Uygulama ekle…")) { vm.addScrollApp(never: never) }
    }

    /// Small secondary text, left-aligned and wrapping (Form footers default to trailing).
    private func note(_ text: String) -> some View {
        Text(text)
            .font(BrandFont.text(10))
            .foregroundColor(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Genel
    private var generalSection: some View {
        SettingsCard {
            HStack {
                Text(L("Language", "Dil"))
                Spacer()
                Picker("", selection: Binding(get: { language }, set: { AppLanguage.select($0) })) {
                    Text("English").tag("en")
                    Text("Türkçe").tag("tr")
                }
                .labelsHidden().fixedSize()
                .accessibilityLabel(Text(L("Language", "Dil")))
            }
            Toggle(L("Drag to snap", "Sürükleyerek yerleştirme"), isOn: $vm.enabled)

            VStack(alignment: .leading, spacing: 4) {
                Toggle(L("Middle-button scrolling (Beta)", "Orta tuşla kaydırma (Beta)"), isOn: $vm.middleScrollEnabled)
                note(L("Hold the middle button and move the mouse to scroll, in any app where the pointer is over scrollable content. A plain click still works; games and design apps are skipped automatically.",
                       "Orta tuşu basılı tutup fareyi oynatınca, işaretçi kaydırılabilir içerikteyken sayfa kayar. Normal tık aynen çalışır; oyunlar ve tasarım uygulamaları otomatik atlanır."))
                if vm.middleScrollEnabled {
                    HStack(spacing: 10) {
                        Text(L("Scroll speed", "Kaydırma hızı"))
                        Slider(value: $vm.middleScrollSpeed, in: 0.25...3)
                        Text(String(format: "%.2f×", vm.middleScrollSpeed)).monospacedDigit().foregroundColor(.secondary)
                    }
                    scrollAppList(L("Always on in", "Her zaman açık"), \.middleScrollApps, never: false)
                    scrollAppList(L("Never in", "Asla"), \.middleScrollNeverApps, never: true)
                }
            }
            .disabled(!vm.enabled)

            VStack(alignment: .leading, spacing: 4) {
                Toggle(L("Launch at login", "Girişte başlat"), isOn: Binding(
                    get: { vm.launchAtLogin },
                    set: { vm.setLaunchAtLogin($0) }
                ))
                if let err = vm.loginError {
                    Text(err)
                        .font(BrandFont.text(10))
                        .foregroundColor(settingsSilver)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            permissionCard(title: vm.trusted ? L("Accessibility allowed", "Erişilebilirlik izni verildi") : L("Accessibility permission required", "Erişilebilirlik izni gerekli"),
                           allowed: vm.trusted, actionTitle: L("Open Settings", "Ayarları Aç")) {
                Permissions.openAccessibilitySettings()
            }

            if vm.tilingConflict {
                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        Text(L("macOS edge tiling may be on", "macOS’in kendi kenar döşemesi açık olabilir"))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundColor(settingsSilver)
                    }
                    Text(L("Built-in window tiling may be on and could conflict with Tunluk. You can turn it off in Desktop & Dock settings.", "macOS’in yerleşik pencere döşemesi açık olabilir ve Tunluk ile çakışabilir. Masaüstü ve Dock ayarlarından kapatman önerilir."))
                        .font(BrandFont.text(10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L("Desktop & Dock Settings", "Masaüstü ve Dock Ayarları")) {
                        Permissions.openDesktopAndDockSettings()
                    }
                }
            }
        }
    }

    // Yerleştirme
    private var snapSection: some View {
        SettingsCard {
            SnapSettingsPreview(triggerDistance: vm.triggerDistance, gap: vm.gap,
                                bottomThirds: vm.bottomEdgeSnaps)
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Snap near screen edges", "Kenara yaklaşınca yerleştir"))
                    .accessibilityHidden(true)
                Picker(L("Snap near screen edges", "Kenara yaklaşınca yerleştir"), selection: $vm.triggerDistance) {
                    Text(L("Very close", "Çok yakın")).tag(3.0)
                    Text(L("Low", "Az")).tag(15.0)
                    Text(L("Normal", "Normal")).tag(30.0)
                    Text(L("Early", "Erken")).tag(45.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Toggle(L("Restore original size when dragging", "Sürükleyince eski boyutuna dön"), isOn: $vm.restoreOnDrag)
            Toggle(L("Show layout bar at the top", "Üstte düzen paneli"), isOn: $vm.snapBarEnabled)
            Toggle(L("Choose a window for the other side", "Karşı taraf için pencere seç"), isOn: $vm.snapAssistEnabled)
            Text(L("After you drop a window, choose another to fill the available space.", "Pencereyi bıraktığında, boş alanı doldurmak için başka bir pencere seçersin."))
                .font(BrandFont.text(10)).foregroundColor(.secondary)
            Toggle(L("Fill the space beside a snapped window", "Yerleşik pencerenin yanındaki boşluğu doldur"), isOn: $vm.fillRemaining)
            Toggle(L("Keyboard tiling (Fn+Control+arrows)", "Klavyeyle yerleştirme (Fn+Ctrl+ok)"), isOn: $vm.keyboardTiling)
            Text(L("macOS Fn+Control+arrow shortcuts use Tunluk's gap.", "macOS'un Fn+Control+ok kısayolları Tunluk'un boşluk ayarıyla yerleşir."))
                .font(BrandFont.text(10)).foregroundColor(.secondary)
            Toggle(L("Resize adjacent windows together", "Yan yana pencereleri birlikte boyutlandır"), isOn: $vm.linkedResize)
            Toggle(L("Sticky display edges", "Ekran kenarında yapış"), isOn: $vm.stickyDisplayEdge)
            Text(L("Slow drags pause at the edge between displays to offer snapping; fast drags pass through.", "Yavaş sürüklemede ekranlar arası kenarda durup yerleştirme sunar; hızlıda direkt geçer."))
                .font(BrandFont.text(10)).foregroundColor(.secondary)
            Toggle(L("Bottom edge → thirds", "Alt kenar → üçte birler"), isOn: $vm.bottomEdgeSnaps)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L("Window gap", "Pencere boşluğu"))
                    Spacer()
                    Text(vm.gap == 0 ? L("None", "Yok") : L("\(Int(vm.gap)) pt", "\(Int(vm.gap)) pt"))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $vm.gap, in: 0...16, step: 2)
            }

            Toggle(L("Give trackpad feedback when snapping", "Kenara gelince trackpad titreşsin"), isOn: $vm.hapticEnabled)
            DisclosureGroup(L("Advanced", "Gelişmiş")) {
                if vm.hapticEnabled {
                    HStack {
                        Picker(L("Feedback", "Titreşim"), selection: $vm.hapticPattern) {
                            Text(L("Light", "Hafif")).tag(0)
                            Text(L("Medium", "Orta")).tag(1)
                            Text(L("Strong", "Belirgin")).tag(2)
                        }
                        .pickerStyle(.segmented)
                        Button(L("Try", "Dene")) { Haptics.tick(force: true) }
                    }
                }

                Toggle(L("Adaptive sensitivity (experimental)", "Adaptif hassasiyet (deneysel)"), isOn: $vm.adaptive)
            }
        } footer: {
            note(L("Very close snaps when the pointer is within 3 pt of the edge.", "Çok yakın seçildiğinde imleç kenara en fazla 3 pt uzaklıktayken pencere yerleşir."))
        }
    }

    // Hariç tutulan uygulamalar
    private var excludedSection: some View {
        SettingsCard {
            if vm.excluded.isEmpty {
                Text(L("No excluded apps", "Hiçbir uygulama hariç tutulmadı"))
                    .foregroundColor(.secondary)
            } else {
                ForEach(vm.excluded, id: \.self) { id in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            let name = SettingsViewModel.displayName(for: id)
                            Text(name)
                            if name != id {
                                Text(id)
                                    .font(BrandFont.text(10))
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            vm.remove(id)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help(L("Remove from list", "Listeden kaldır"))
                        .accessibilityLabel(L("Remove \(SettingsViewModel.displayName(for: id))", "\(SettingsViewModel.displayName(for: id)) uygulamasını kaldır"))
                    }
                }
            }
            Button(L("Add App…", "Uygulama ekle…")) { vm.addApp() }
        } header: {
            Text(L("Excluded apps", "Hariç tutulan uygulamalar"))
        } footer: {
            note(L("Windows from these apps will skip snapping when dragged.", "Bu uygulamaların pencereleri sürüklenirken yerleştirme yapılmaz."))
        }
    }
}

private let settingsSilver = Color(white: 0.773)

/// Label on the left, switch pinned to the trailing edge (the grouped-form look).
private struct TrailingSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.accessibilityHidden(true)
            Spacer(minLength: 12)
            let control = Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden().toggleStyle(.switch)
            if #available(macOS 15, *) {
                control.accessibilityLabel { _ in configuration.label }
            } else {
                control
            }
        }
    }
}

/// The Tunluk mark as hairline outlines: app body plus the four panes (same 700-unit grid as the menu-bar glyph).
private struct LineArtLogo: View {
    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 700
            func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: x * s, y: y * s, width: w * s, height: h * s)
            }
            let line = StrokeStyle(lineWidth: 1.4, lineJoin: .round)
            let color = GraphicsContext.Shading.color(Color(white: 0.86))
            ctx.stroke(Path(roundedRect: r(0, 0, 700, 700).insetBy(dx: 0.7, dy: 0.7), cornerRadius: 170 * s),
                       with: color, style: line)
            // The icon's dividers: one horizontal bar, a short vertical in the top row, one in the bottom row.
            var t = Path()
            t.move(to: CGPoint(x: 0, y: 280 * s)); t.addLine(to: CGPoint(x: 700 * s, y: 280 * s))
            t.move(to: CGPoint(x: 496 * s, y: 0)); t.addLine(to: CGPoint(x: 496 * s, y: 280 * s))
            t.move(to: CGPoint(x: 350 * s, y: 280 * s)); t.addLine(to: CGPoint(x: 350 * s, y: 700 * s))
            ctx.stroke(t, with: color, style: line)
        }
        .accessibilityLabel("Tunluk")
    }
}

private struct SettingsCard<Content: View, Header: View, Footer: View>: View {
    let content: Content
    let header: Header
    let footer: Footer

    init(@ViewBuilder content: () -> Content,
         @ViewBuilder header: () -> Header = { EmptyView() },
         @ViewBuilder footer: () -> Footer = { EmptyView() }) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header.font(BrandFont.text(14, .semibold))
            content
            footer
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(15)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.095)))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(Color(white: 0.188), lineWidth: 1))
    }
}

/// Quiet outlined button; the disabled state stays legible (about 3:1 text contrast) but clearly dimmer.
private struct SettingsRestoreButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BrandFont.text(13))
            .foregroundStyle(isEnabled ? Color(white: 0.92) : Color(white: 0.5))
            .padding(.horizontal, 12)
            .frame(minWidth: 128, minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(.white.opacity(isEnabled ? (configuration.isPressed ? 0.06 : 0.12) : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(settingsSilver.opacity(isEnabled ? 0.45 : 0.3), lineWidth: 1))
            .contentShape(Rectangle())
    }
}

private struct SettingsPrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BrandFont.text(12, .semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.white.opacity(configuration.isPressed ? 0.78 : 1), in: Capsule())
    }
}

// MARK: - Live setting illustrations

private struct SnapSettingsPreview: View {
    let triggerDistance: Double
    let gap: Double
    let bottomThirds: Bool

    private var edgeWidth: CGFloat { CGFloat(triggerDistance / 45) * 24 + 2 }
    private var tileGap: CGFloat { CGFloat(gap / 16) * 15 + 2 }

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 7) {
                Text(L("EDGE DETECTION", "KENAR ALGILAMA")).font(BrandFont.text(10, .semibold))
                    .foregroundStyle(.secondary)
                ZStack(alignment: .leading) {
                    screenFrame
                    RoundedRectangle(cornerRadius: 3)
                        .fill(settingsSilver.opacity(0.28))
                        .frame(width: edgeWidth, height: 53)
                        .padding(.leading, 4)
                    Rectangle().fill(settingsSilver).frame(width: 2, height: 53)
                        .padding(.leading, 4)
                }
                .frame(width: 104, height: 64)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(L("WINDOW GAP", "PENCERE BOŞLUĞU")).font(BrandFont.text(10, .semibold))
                    .foregroundStyle(.secondary)
                ZStack {
                    screenFrame
                    HStack(spacing: tileGap) {
                        tile
                        tile
                    }
                    .padding(.horizontal, 7)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                }
                .frame(width: 104, height: 64)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(L("BOTTOM EDGE", "ALT KENAR")).font(BrandFont.text(10, .semibold))
                    .foregroundStyle(.secondary)
                ZStack {
                    screenFrame
                    HStack(spacing: 3) {
                        ForEach(0..<(bottomThirds ? 3 : 0), id: \.self) { _ in tile }
                    }
                    .padding(.horizontal, 7)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                }
                .frame(width: 104, height: 64)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(settingsSilver.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Snapping preview", "Yerleştirme önizlemesi"))
    }

    private var screenFrame: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: 1).fill(Color.secondary.opacity(0.28))
                    .frame(height: 4).padding(.horizontal, 5).padding(.top, 4)
            }
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1))
    }

    private var tile: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(settingsSilver.opacity(0.3))
            .overlay(RoundedRectangle(cornerRadius: 3)
                .strokeBorder(settingsSilver.opacity(0.7), lineWidth: 1))
    }
}

private struct SwitcherSettingsPreview: View {
    let size: SwitcherSize

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "command")
                .font(BrandFont.text(15, .medium))
                .foregroundStyle(settingsSilver)
                .frame(width: 30)
            ForEach(0..<3, id: \.self) { index in
                RoundedRectangle(cornerRadius: 7)
                    .fill(index == 0 ? settingsSilver.opacity(0.28) : Color.secondary.opacity(0.12))
                    .overlay(RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(index == 0 ? settingsSilver : Color.secondary.opacity(0.3),
                                      lineWidth: index == 0 ? 1.5 : 1))
                    .overlay {
                        Image(systemName: ["rectangle.on.rectangle", "doc.text", "safari"][index])
                            .font(BrandFont.text(15))
                            .foregroundStyle(index == 0 ? settingsSilver : Color.secondary)
                    }
                    .frame(width: 58 * size.scale, height: 42 * size.scale)
            }
            Spacer(minLength: 0)
            Text(size.title).font(BrandFont.text(10)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 70)
        .padding(.horizontal, 12)
        .background(settingsSilver.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Window switcher size preview: \(size.title)", "Pencere değiştirici boyut önizlemesi: \(size.title)"))
    }
}
