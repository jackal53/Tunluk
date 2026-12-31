import TunlukCore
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
            w.title = L("Tunluk Settings", "Tunluk Ayarları")
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 744, height: 520))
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
            for (index, page) in ([SettingsPage.allCases[0]] + SettingsPage.allCases).enumerated() {
                // The first pass is a warm-up: AppKit's very first SwiftUI draw comes out blank.
                let hosting = NSHostingView(rootView: SettingsView(initialPage: page, contentHeight: 1600))
                // Taller than the real window and not clamped to the screen, so the whole page can be checked.
                let frame = NSRect(x: 0, y: 0, width: 744, height: 1600)
                let window = NSWindow(contentRect: frame, styleMask: [.borderless],
                                      backing: .buffered, defer: false)
                if let a = devRenderAppearance() { window.appearance = a }
                window.contentView = hosting
                hosting.frame = frame
                for _ in 0..<8 {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                    hosting.layoutSubtreeIfNeeded()
                }
                // Pages size to their content: shrink the host to that height, then render it.
                let fitted = NSRect(x: 0, y: 0, width: 744, height: min(hosting.fittingSize.height, frame.height))
                window.setContentSize(fitted.size)
                hosting.frame = fitted
                for _ in 0..<3 {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                    hosting.layoutSubtreeIfNeeded()
                }
                hosting.displayIfNeeded()
                let used = hosting.bounds
                guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: used) else {
                    print("settings render failed: \(page.title)")
                    window.orderOut(nil)
                    continue
                }
                hosting.cacheDisplay(in: used, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]) else {
                    print("settings PNG failed: \(page.title)")
                    window.orderOut(nil)
                    continue
                }
                if index == 0 { window.orderOut(nil); continue }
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
    @Published var pausedUntil = Settings.shared.pausedUntil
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
    @Published var shortcutFailure = WindowSwitcher.shortcutFailure
    @Published var screenRecordingAllowed: Bool

    @Published var launchAtLogin: Bool
    @Published var loginError: String?
    @Published var limited = Permissions.isLimited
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
        limited = Permissions.isLimited
        tilingConflict = NativeTiling.edgeTilingProbablyOn
        let margins = SystemWindowAppearance.tiledMargins
        tiledMargins = margins ?? false   // a missing key means no margins on this macOS
        tiledMarginsCustomized = SystemWindowAppearance.canRestore(.tiledMargins)
        let radius = SystemWindowAppearance.cornerRadius
        cornerRadiusValue = radius ?? Self.sliderStartRadius
        cornerRadiusCustomized = SystemWindowAppearance.canRestore(.cornerRadius)
    }

    func refreshActivity() {
        refreshing = true
        defer { refreshing = false }
        if enabled != s.enabled { enabled = s.enabled }
        if pausedUntil != s.pausedUntil { pausedUntil = s.pausedUntil }
    }

    func refreshStatus() {
        refreshActivity()
        refreshing = true
        defer { refreshing = false }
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
        shortcutFailure = WindowSwitcher.shortcutFailure
        trusted = Permissions.isTrusted
        limited = Permissions.isLimited
        tilingConflict = NativeTiling.edgeTilingProbablyOn
        launchAtLogin = LoginItem.isEnabled
        refreshAppearance()
    }

    private func refreshAppearance() {
        let margins = SystemWindowAppearance.tiledMargins
        tiledMargins = margins ?? false   // a missing key means no margins on this macOS
        tiledMarginsCustomized = SystemWindowAppearance.canRestore(.tiledMargins)
        let radius = SystemWindowAppearance.cornerRadius
        cornerRadiusValue = radius ?? Self.sliderStartRadius
        cornerRadiusCustomized = SystemWindowAppearance.canRestore(.cornerRadius)
    }

    func setTiledMargins(_ on: Bool) {
        do {
            try SystemWindowAppearance.setTiledMargins(on)
            appearanceError = nil
            appearanceNotice = L("Check the change in newly tiled windows.", "Yeni döşenen pencerelerde değişikliği kontrol et.")
        } catch { appearanceError = error.localizedDescription }
        refreshAppearance()
    }

    @MainActor
    func resetAppearance() {
        guard !SystemWindowAppearance.uninstalling else { return }
        var ids: [SystemSettingID] = [.tiledMargins]
        if #available(macOS 26, *) { ids.append(.cornerRadius) }
        let results = SystemWindowAppearance.restore(ids)
        let failures = results.compactMap { entry -> String? in
            guard case .failed(let reason, _) = entry.outcome else { return nil }
            return SystemWindowAppearance.name(entry.id) + " — " + reason
        }
        appearanceError = failures.isEmpty ? nil : failures.joined(separator: "\n")
        let changed = results.contains { $0.outcome == .restored || $0.outcome == .restoredLegacy }
        appearanceNotice = failures.isEmpty && changed
            ? L("Changes restored. Reopen affected apps if necessary.", "Değişiklikler geri alındı. Gerekirse etkilenen uygulamaları yeniden aç.") : nil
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

    func setLaunchAtLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
            loginError = nil
        } catch {
            loginError = L("\(error.localizedDescription) (Run the app from /Applications.)", "\(error.localizedDescription) (Uygulama /Applications içinden .app olarak çalışmalı.)", "\(error.localizedDescription)（请从“应用程序”文件夹运行。）")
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
        panel.title = never
            ? L("Choose an app to never scroll in", "Kaydırma yapılmayacak uygulamayı seç", "选择始终禁用滚动的应用")
            : L("Choose an app to always scroll in", "Her zaman kaydırma yapılacak uygulamayı seç", "选择始终启用滚动的应用")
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
    case general, snap, middleScroll, switcher, system, excluded, about

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .general: return L("General", "Genel")
        case .snap: return L("Snapping", "Yerleştirme")
        case .middleScroll: return L("Middle-button scrolling", "Orta tuşla kaydırma")
        case .switcher: return L("Window Switcher", "Pencere Değiştirici")
        case .system: return L("macOS System", "macOS Sistemi")
        case .excluded: return L("Excluded Apps", "Hariç Tutulan Uygulamalar")
        case .about: return L("About", "Hakkında")
        }
    }

    var intro: String {
        switch self {
        case .general: return L("Language, startup and the permissions Tunluk needs.", "Dil, açılış ve Tunluk’un ihtiyaç duyduğu izinler.")
        case .snap: return L("Drag a window to a screen edge and it snaps into place.", "Pencereyi ekran kenarına sürükle, yerine otursun.")
        case .middleScroll: return L("Scroll by holding the middle mouse button and moving the mouse.", "Orta fare tuşunu basılı tutup fareyi oynatarak kaydır.")
        case .switcher: return L("Switch between individual windows, not just apps.", "Aynı uygulamanın pencereleri arasında da geçiş yap.")
        case .system: return L("Settings for macOS’s own window tiling.", "macOS’in kendi pencere döşemesi ayarları.")
        case .excluded: return L("Apps that Tunluk leaves alone.", "Tunluk’un dokunmadığı uygulamalar.")
        case .about: return L("Version, credits and uninstall.", "Sürüm, bilgiler ve kaldırma.")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .snap: return "rectangle.3.group"
        case .middleScroll: return "computermouse"
        case .switcher: return "square.on.square"
        case .system: return "macwindow"
        case .excluded: return "app.badge"
        case .about: return "info.circle"
        }
    }

    var fileName: String {
        switch self {
        case .general: return "genel"
        case .snap: return "yerlestirme"
        case .middleScroll: return "orta-tus-kaydirma"
        case .switcher: return "pencere-degistirici"
        case .system: return "macos-sistemi"
        case .excluded: return "haric-uygulamalar"
        case .about: return "hakkinda"
        }
    }
}

private final class SettingsNavigation: ObservableObject {
    @Published var selection: SettingsPage
    @Published var pageHeight: CGFloat = 0
    @Published var advancedOpen = false

    init(selection: SettingsPage) { self.selection = selection }
}

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct SettingsView: View {
    @AppStorage("appLanguage") private var language = AppLanguage.en.rawValue
    @StateObject private var vm = SettingsViewModel()
    @StateObject private var navigation: SettingsNavigation
    @FocusState private var focusedPage: SettingsPage?

    private var screenPermission: some View {
        SStatusRow(label: PermissionCopy.screenTitle,
                   help: L("Optional for previews. Audio-only access cannot show windows. Tunluk records no sound. Without screen access, the switcher shows icons.",
                           "Önizlemeler için isteğe bağlı. Yalnızca ses izniyle pencere görüntülenemez. Tunluk ses kaydetmez. Ekran izni yoksa simgeler gösterilir.",
                           "窗口预览为可选功能。仅允许录音无法预览窗口。Tunluk 不录音，未授权录屏时显示图标。"),
                   allowed: vm.screenRecordingAllowed) {
            vm.requestScreenRecording()
        }
    }

    /// Upper bound for the window height: pages size to their content up to this, then scroll.
    private let maxHeight: CGFloat
    private let headerHeight: CGFloat = 84
    private let minHeight: CGFloat = 420

    init(initialPage: SettingsPage = .general, contentHeight: CGFloat = 640) {
        self.maxHeight = contentHeight
        _navigation = StateObject(wrappedValue: SettingsNavigation(selection: initialPage))
    }

    private var windowHeight: CGFloat {
        min(maxHeight, max(minHeight, headerHeight + navigation.pageHeight))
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
            Rectangle().fill(sInk(0.10)).frame(width: 0.5)
            detail
        }
        .id(language)
        .tint(settingsSilver)
        .grayscale(1)
        .font(BrandFont.text(13))
        .frame(width: 744, height: windowHeight)
        .onAppear { vm.refreshStatus() }
        .onReceive(NotificationCenter.default.publisher(for: .placementActivityChanged)) { _ in
            vm.refreshActivity()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if (note.object as? NSWindow)?.title == L("Tunluk Settings", "Tunluk Ayarları") { vm.refreshStatus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            vm.refreshStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: .switcherTapStatusChanged)) { _ in
            vm.switcherTapFailed = WindowSwitcher.commandTabTapFailed
            vm.shortcutFailure = WindowSwitcher.shortcutFailure
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                LineArtLogo()
                    .frame(width: 34, height: 34)
                    .padding(2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("Tunluk", "Tunluk")).font(BrandFont.wordmark(13))
                    Text(L("Version \(version)", "Sürüm \(version)", "版本 \(version)")).font(BrandFont.text(10)).foregroundColor(settingsHelp)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 22)

            VStack(spacing: 2) {
                ForEach(SettingsPage.allCases) { page in
                    let selected = navigation.selection == page
                    Button {
                        navigation.selection = page
                        focusedPage = page
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: page.symbol)
                                .font(.system(size: 16, weight: .regular))
                                .foregroundStyle(selected ? sGrey(light: 0.08, dark: 1) : settingsSilver)
                                .frame(width: 22)
                                .accessibilityHidden(true)
                            Text(page.title).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 7).fill(settingsSilver.opacity(selected ? 0.12 : 0)))
                        .overlay(alignment: .leading) {
                            if selected {
                                Capsule().fill(settingsSilver).frame(width: 2, height: 16).padding(.leading, 2)
                            }
                        }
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
        .frame(minWidth: 220)
        .fixedSize(horizontal: true, vertical: false)
        .background(sGrey(light: 0.925, dark: 0.08))
    }

    // MARK: Detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(navigation.selection.title)
                    .font(BrandFont.text(22, .semibold))
                Text(navigation.selection.intro)
                    .font(BrandFont.text(12))
                    .foregroundColor(settingsHelp)
                    .lineLimit(2)
            }
            .padding(.horizontal, 22)
            .padding(.top, 22)
            .frame(height: headerHeight, alignment: .topLeading)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch navigation.selection {
                        case .general: generalPage
                        case .snap: snapPage
                        case .middleScroll: middleScrollPage
                        case .switcher: switcherPage
                        case .system:
                            if #available(macOS 15, *) {
                                systemPage
                            } else {
                                SGroup {
                                    SInfoRow(L("These settings require macOS 15 or later.", "Bu ayarlar macOS 15 veya daha yenisinde kullanılabilir."))
                                }
                            }
                        case .excluded: excludedPage
                        case .about: aboutPage
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { geo in
                        Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                    })
                }
                .onPreferenceChange(ContentHeightKey.self) { navigation.pageHeight = $0 }
                .onChange(of: navigation.advancedOpen) { open in
                    if open {
                        proxy.scrollTo("snapAdvancedOptions", anchor: .bottom)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(sGrey(light: 0.962, dark: 0.06))
    }

    // MARK: General

    private var generalPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            SGroup {
                SRow(L("Language", "Dil")) {
                    Picker("", selection: Binding(get: { language }, set: { AppLanguage.select($0) })) {
                        Text("English").tag("en")
                        Text("Türkçe").tag("tr")
                        Text("简体中文").tag(AppLanguage.zhHans.rawValue)
                    }
                    .labelsHidden()
                    .accessibilityLabel(Text(L("Language", "Dil")))
                    .controlWidth()
                }
                SToggleRow(L("Launch at login", "Girişte başlat"),
                           help: vm.loginError, isOn: Binding(
                    get: { vm.launchAtLogin },
                    set: { vm.setLaunchAtLogin($0) }
                ))
            }

            SGroup(L("Permissions", "İzinler")) {
                SStatusRow(label: PermissionCopy.controlTitle,
                           help: Permissions.scopeUnavailable ? PermissionCopy.scopeWarning : PermissionCopy.modern
                               ? L("Choose which apps allow Tunluk to move and resize windows. Check here if a window won’t move.",
                                   "Tunluk’un yönetebileceği uygulamaları seç. Pencere taşınmıyorsa uygulamanın iznini kontrol et.",
                                   "选择允许 Tunluk 移动和调整窗口大小的应用。若窗口无响应，请检查该应用的权限。")
                               : L("Needed to move and resize windows.", "Pencereleri taşımak ve boyutlandırmak için gerekli."),
                           allowed: vm.trusted || vm.limited, limited: vm.limited, manage: PermissionCopy.modern || vm.limited) {
                    Permissions.openAccessibilitySettings()
                }
                if #available(macOS 14, *) {
                    screenPermission
                }
            }

            if vm.tilingConflict {
                SGroup(L("Heads-up", "Dikkat")) {
                    SRow(L("macOS edge tiling may be on", "macOS’in kendi kenar döşemesi açık olabilir"),
                         help: L("If it conflicts with Tunluk, turn it off in Desktop & Dock settings.",
                                 "Tunluk ile çakışırsa Masaüstü ve Dock ayarlarından kapatabilirsin.")) {
                        Button(L("Desktop & Dock Settings", "Masaüstü ve Dock Ayarları")) {
                            Permissions.openDesktopAndDockSettings()
                        }
                        .buttonStyle(SettingsButton())
                    }
                }
            }
        }
    }

    private var activityStatus: some View {
        SGroup {
            if !vm.trusted {
                SStatusRow(label: PermissionCopy.controlTitle,
                           help: L("Allow \(PermissionCopy.controlTitle) to use snapping and scrolling.", "Yerleştirme ve kaydırma için \(PermissionCopy.controlTitle) iznini ver.", "请授予\(PermissionCopy.controlTitle)权限以使用贴靠和滚动。"),
                           allowed: false) {
                    Permissions.openAccessibilitySettings()
                }
            } else if Permissions.scopeUnavailable {
                SInfoRow(PermissionCopy.scopeWarning, warning: true)
            } else if vm.limited {
                SInfoRow(L("\(PermissionCopy.controlTitle) is limited to selected apps.", "\(PermissionCopy.controlTitle) izni yalnızca seçili uygulamalarla sınırlı.", "\(PermissionCopy.controlTitle)权限仅限所选应用。"))
            }
            if !vm.enabled, let until = vm.pausedUntil {
                let time = DateFormatter.localizedString(from: until, dateStyle: .short, timeStyle: .short)
                SInfoRow(L("Snapping and scrolling paused until \(time). Turn on snapping to resume early.",
                           "Yerleştirme ve kaydırma \(time) zamanına kadar duraklatıldı. Erken devam etmek için yerleştirmeyi aç.",
                           "贴靠和滚动已暂停至 \(time)。开启贴靠即可提前恢复。"))
            } else if !vm.enabled {
                SInfoRow(L("Snapping and scrolling are off. Enable dragging in Snapping.", "Yerleştirme ve kaydırma kapalı. Yerleştirme sayfasından sürükleyerek yerleştirmeyi aç.", "贴靠和滚动已关闭。请在“窗口贴靠”中开启“拖移贴靠”。"))
            } else if vm.trusted && !Permissions.scopeUnavailable {
                SInfoRow(vm.middleScrollEnabled
                    ? L("Snapping and scrolling enabled", "Yerleştirme ve kaydırma açık", "贴靠和滚动已启用")
                    : L("Snapping enabled · Scrolling off", "Yerleştirme açık · Kaydırma kapalı", "贴靠已启用 · 滚动已关闭"))
            }
        }
    }

    // MARK: Snapping

    private var snapPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            activityStatus
            SnapSettingsPreview(triggerDistance: vm.triggerDistance, gap: vm.gap,
                                bottomThirds: vm.bottomEdgeSnaps)
                .dimmed(!vm.enabled)

            SGroup(L("Drag", "Sürükleme")) {
                SToggleRow(L("Drag to snap", "Sürükleyerek yerleştirme"),
                           help: L("Turns snapping on or off. Middle-button scrolling also needs this on.",
                                   "Yerleştirmeyi açar veya kapatır. Orta tuşla kaydırma da bunun açık olmasını ister."),
                           isOn: $vm.enabled)
                Group {
                    SRow(L("Snap near screen edges", "Kenara yaklaşınca yerleştir"),
                         help: L("“Very close” snaps when the pointer is within 3 pt of the edge.",
                                 "“Çok yakın” seçilince imleç kenara en fazla 3 pt uzaklıktayken pencere yerleşir.")) {
                        Picker(L("Snap near screen edges", "Kenara yaklaşınca yerleştir"), selection: $vm.triggerDistance) {
                            Text(L("Very close", "Çok yakın")).tag(3.0)
                            Text(L("Low", "Az")).tag(15.0)
                            Text(L("Normal", "Normal")).tag(30.0)
                            Text(L("Early", "Erken")).tag(45.0)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .accessibilityLabel(Text(L("Snap near screen edges", "Kenara yaklaşınca yerleştir")))
                        .controlWidth()
                    }
                    SToggleRow(L("Restore original size when dragging", "Sürükleyince eski boyutuna dön"), isOn: $vm.restoreOnDrag)
                    SToggleRow(L("Show layout bar at the top", "Üstte düzen paneli"), isOn: $vm.snapBarEnabled)
                    SToggleRow(L("Choose a window for the other side", "Karşı taraf için pencere seç"),
                               help: L("After you drop a window, choose another to fill the available space.",
                                       "Pencereyi bıraktığında, boş alanı doldurmak için başka bir pencere seçersin."),
                               isOn: $vm.snapAssistEnabled)
                    SToggleRow(L("Fill the space beside a snapped window", "Yerleşik pencerenin yanındaki boşluğu doldur"), isOn: $vm.fillRemaining)
                }
                .dimmed(!vm.enabled)
            }

            SGroup(L("Gap & layout", "Boşluk ve düzen")) {
                SRow(L("Window gap", "Pencere boşluğu"),
                     help: L("Only for windows Tunluk places.", "Yalnız Tunluk ile yerleşen pencereler için.")) {
                    HStack(spacing: 10) {
                        Slider(value: $vm.gap, in: 0...16, step: 2)
                            .accessibilityLabel(Text(L("Window gap", "Pencere boşluğu")))
                            .frame(width: 160)
                        Text(vm.gap == 0 ? L("None", "Yok") : L("\(Int(vm.gap)) pt", "\(Int(vm.gap)) pt"))
                            .foregroundColor(settingsHelp)
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                SToggleRow(L("Bottom edge → thirds", "Alt kenar → üçte birler"), isOn: $vm.bottomEdgeSnaps)
                SToggleRow(L("Resize adjacent windows together", "Yan yana pencereleri birlikte boyutlandır"), isOn: $vm.linkedResize)
            }
            .dimmed(!vm.enabled)

            SGroup(L("Keyboard", "Klavye")) {
                SToggleRow(L("Keyboard tiling (Fn+Control+arrows)", "Klavyeyle yerleştirme (Fn+Control+ok)"),
                           help: L("macOS Fn+Control+arrow shortcuts use Tunluk’s gap.",
                                   "macOS’in Fn+Control+ok kısayolları Tunluk’un boşluk ayarıyla yerleşir."),
                           isOn: $vm.keyboardTiling)
            }
            .dimmed(!vm.enabled)

            SGroup(L("Multiple displays", "Birden çok ekran")) {
                SToggleRow(L("Sticky display edges", "Ekran kenarında yapışma"),
                           help: L("Slow drags pause at the edge between displays to offer snapping; fast drags pass through.",
                                   "Yavaş sürüklemede ekranlar arası kenarda durup yerleştirme sunar; hızlıda direkt geçer."),
                           isOn: $vm.stickyDisplayEdge)
            }
            .dimmed(!vm.enabled)

            SGroup {
                Button { navigation.advancedOpen.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: navigation.advancedOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 12)
                            .accessibilityHidden(true)
                        Text(L("Advanced", "Gelişmiş"))
                    }
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .padding(.horizontal, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(Text(navigation.advancedOpen ? L("Expanded", "Genişletildi", "已展开") : L("Collapsed", "Daraltıldı", "已折叠")))

                if navigation.advancedOpen {
                    VStack(spacing: 0) {
                        SToggleRow(L("Give trackpad feedback when snapping", "Kenara gelince trackpad titreşsin"), isOn: $vm.hapticEnabled)
                        if vm.hapticEnabled {
                            SRow(L("Feedback strength", "Titreşim gücü")) {
                                HStack(spacing: 8) {
                                    Picker(L("Feedback strength", "Titreşim gücü"), selection: $vm.hapticPattern) {
                                        Text(L("Light", "Hafif")).tag(0)
                                        Text(L("Medium", "Orta")).tag(1)
                                        Text(L("Strong", "Güçlü")).tag(2)
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()
                                    .accessibilityLabel(Text(L("Feedback strength", "Titreşim gücü")))
                                    .frame(width: 196)
                                    Button(L("Try", "Dene")) { Haptics.tick(force: true) }
                                        .buttonStyle(SettingsButton())
                                }
                            }
                        }
                        SToggleRow(L("Adaptive sensitivity (experimental)", "Adaptif hassasiyet (deneysel)"), isOn: $vm.adaptive)
                    }
                    .padding(.top, 6)
                    .id("snapAdvancedOptions")
                }
            }
            .dimmed(!vm.enabled)
        }
    }

    // MARK: Middle-button scrolling

    private var middleScrollPage: some View {
        let on = vm.enabled && vm.middleScrollEnabled
        return VStack(alignment: .leading, spacing: 20) {
            activityStatus
            SGroup {
                SToggleRow(L("Middle-button scrolling (Beta)", "Orta tuşla kaydırma (Beta)"),
                           help: L("Hold the middle button and move the mouse to scroll, in any app where the pointer is over scrollable content. A plain click still works; games and design apps are skipped automatically.",
                                   "Orta tuşu basılı tutup fareyi oynatınca, işaretçi kaydırılabilir içerikteyken sayfa kayar. Normal tık aynen çalışır; oyunlar ve tasarım uygulamaları otomatik atlanır."),
                           isOn: $vm.middleScrollEnabled)
                    .dimmed(!vm.enabled)
            }

            VStack(alignment: .leading, spacing: 20) {
                SGroup(L("Speed", "Hız")) {
                    SRow(L("Scroll speed", "Kaydırma hızı")) {
                        HStack(spacing: 10) {
                            Slider(value: $vm.middleScrollSpeed, in: 0.25...3)
                                .accessibilityLabel(Text(L("Scroll speed", "Kaydırma hızı")))
                                .frame(width: 160)
                            Text(String(format: "%.2f×", locale: Locale(identifier: language), vm.middleScrollSpeed))
                                .monospacedDigit().foregroundColor(settingsHelp)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }
                scrollAppGroup(title: L("Always on in", "Her zaman açık"),
                               help: L("Scrolls in these apps even where the automatic rules would skip them.",
                                       "Otomatik kurallar atlasa bile bu uygulamalarda kaydırır."),
                               list: \.middleScrollApps, never: false)
                scrollAppGroup(title: L("Never in", "Asla"),
                               help: L("Never scrolls in these apps, even where it would normally work.",
                                       "Normalde çalışsa bile bu uygulamalarda hiç kaydırmaz."),
                               list: \.middleScrollNeverApps, never: true)
            }
            .padding(.leading, 16)
            .disabled(!on)
            .opacity(on ? 1 : 0.85)
        }
    }

    private func scrollAppGroup(title: String, help: String,
                                list: ReferenceWritableKeyPath<SettingsViewModel, [String]>, never: Bool) -> some View {
        SGroup(title, help: help) {
            appRows(vm[keyPath: list], empty: L("No apps added yet", "Henüz uygulama eklenmedi")) { id in
                vm[keyPath: list].removeAll { $0 == id }
            }
            SAddRow(label: L("Add app to \(title)", "“\(title)” listesine uygulama ekle", "将应用添加到“\(title)”")) { vm.addScrollApp(never: never) }
        }
    }

    // MARK: Window switcher

    private var switcherPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            SGroup {
                SToggleRow(L("Enable window switcher", "Pencere değiştiriciyi etkinleştir"), isOn: $vm.switcherEnabled)
            }
            if vm.switcherEnabled {
                SGroup(L("Shortcut", "Kısayol")) {
                    SRow(L("Shortcut", "Kısayol")) {
                        Picker(L("Shortcut", "Kısayol"), selection: $vm.switcherShortcut) {
                            ForEach(SwitcherShortcut.allCases, id: \.rawValue) { shortcut in
                                Text(shortcut.title).tag(shortcut)
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel(Text(L("Shortcut", "Kısayol")))
                        .controlWidth()
                    }
                    // "⌘ ⌥ Tab" -> "⌘ ⌥": the keys to keep held.
                    let held = vm.switcherShortcut.title.replacingOccurrences(of: " Tab", with: "")
                    SInfoRow(L("Hold \(held) and press Tab to select a window. Release to switch. Space opens search, Return switches, and Esc cancels.",
                                 "\(held) basılı tutup Tab’a basarak seç; bırakınca pencereye geç. Boşluk aramayı açar; Enter geçiş, Esc iptal eder.",
                                 "按住 \(held) 并按 Tab 选择窗口，松开即可切换。空格键打开搜索，回车键切换，Esc 取消。"))
                    if vm.switcherShortcut == .commandTab {
                        SInfoRow(L("While Tunluk is running, this shortcut opens Tunluk’s switcher instead of the macOS app switcher.",
                                   "Bu seçenekte Tunluk çalışırken macOS’in kendi uygulama değiştiricisi bu tuşla açılmaz."))
                    }
                    if vm.switcherTapFailed {
                        SInfoRow(L("⌘ Tab needs the \(PermissionCopy.controlTitle) permission. Check your permissions.",
                                   "⌘ Tab için \(PermissionCopy.controlTitle) iznini kontrol et.",
                                   "请检查 ⌘ Tab 所需的\(PermissionCopy.controlTitle)权限。"), warning: true)
                    }
                    if let failure = vm.shortcutFailure {
                        SInfoRow(failure.message, warning: true)
                    }
                    if vm.switcherTapFailed || vm.shortcutFailure != nil {
                        SRow(L("Choose another shortcut or retry.", "Başka bir kısayol seç veya yeniden dene.",
                               "请选择其他快捷键或重试。")) {
                            Button(L("Retry", "Yeniden dene", "重试")) {
                                NotificationCenter.default.post(name: .switcherRetryRequested, object: nil)
                            }
                        }
                    }
                }

                SGroup(L("Appearance", "Görünüm")) {
                    SRow(L("Style", "Stil")) {
                        Picker(L("Style", "Stil"), selection: $vm.switcherStyle) {
                            ForEach(SwitcherStyle.allCases, id: \.rawValue) { style in
                                Text(style.title).tag(style)
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel(Text(L("Style", "Stil")))
                        .controlWidth()
                    }
                    SRow(L("Size", "Boyut"),
                         help: L("Applies to the Thumbnails style.", "Küçük resimler stilinde geçerlidir.")) {
                        Picker(L("Size", "Boyut"), selection: $vm.switcherSize) {
                            ForEach(SwitcherSize.allCases, id: \.rawValue) { size in
                                Text(size.title).tag(size)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .accessibilityLabel(Text(L("Size", "Boyut")))
                        .controlWidth()
                    }
                    .dimmed(vm.switcherStyle != .thumbnails)
                    if vm.switcherStyle == .thumbnails {
                        SwitcherSettingsPreview(size: vm.switcherSize)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                    }
                }

                SGroup(L("Which windows", "Hangi pencereler")) {
                    SRow(L("Visible windows", "Gösterilen pencereler")) {
                        Picker(L("Visible windows", "Gösterilen pencereler"), selection: $vm.switcherScreens) {
                            ForEach(SwitcherScreens.allCases, id: \.rawValue) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel(Text(L("Visible windows", "Gösterilen pencereler")))
                        .controlWidth()
                    }
                    SToggleRow(L("Show minimized windows", "Küçültülmüş pencereleri göster"), isOn: $vm.switcherShowMinimized)
                    SToggleRow(L("Show hidden apps", "Gizlenmiş uygulamaları göster"), isOn: $vm.switcherShowHidden)
                    SToggleRow(L("Show windows on other desktops", "Başka masaüstündeki pencereleri göster"), isOn: $vm.switcherShowOtherSpaces)
                    SToggleRow(L("Show status badges", "Durum etiketlerini göster"),
                               help: L("Marks windows as Minimized, Hidden or Other desktop.",
                                       "Pencereleri Küçültüldü, Gizli veya Başka masaüstü olarak işaretler."),
                               isOn: $vm.switcherShowBadges)
                }

                SGroup(L("Preview", "Önizleme")) {
                    SToggleRow(L("Enlarge selected window preview", "Seçili pencere önizlemesini büyüt"),
                               help: L("As you press Tab, the selected window’s preview expands in place. The background may appear blurred.",
                                       "Açıkken Tab ile gezerken seçili pencerenin görüntüsü yerinde büyütülür; arka plan bulanık görünebilir."),
                               isOn: $vm.switcherPreviewSelected)
                }

                if #available(macOS 14, *) {
                    SGroup(L("Permissions", "İzinler")) { screenPermission }
                }
            }
        }
    }

    // MARK: macOS System

    @available(macOS 15, *)
    private var systemPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            SGroup {
                SInfoRow(L("These settings change macOS preferences for your account, not just Tunluk.",
                           "Bu ayarlar yalnızca Tunluk’u değil, kullanıcı hesabındaki macOS tercihlerini değiştirir."),
                         warning: true)
            }

            SGroup(L("Tiling", "Döşeme")) {
                SToggleRow(L("Gaps in macOS tiling", "macOS döşemesinde boşluk"),
                           help: L("For windows tiled with the green button or macOS’s own tiling. Windows you drag with Tunluk use Window gap on the Snapping page.",
                                   "Yeşil düğmeyle ya da macOS’in kendi döşemesiyle yerleşen pencereler için. Tunluk ile sürüklediklerinde Yerleştirme’deki Pencere boşluğu geçerli."),
                           isOn: Binding(get: { vm.tiledMargins }, set: { vm.setTiledMargins($0) }))
                TilingMarginsPreview(margins: vm.tiledMargins)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .settingsRowTopLine()
            }

            // Window corner radius lives in the beta only; Reset below still restores a radius set earlier.

            SGroup(L("Reset", "Sıfırla")) {
                SRow(L("Undo Tunluk changes", "Tunluk değişikliklerini geri al"),
                     help: L("Restores macOS settings that Tunluk changed.", "Tunluk’un değiştirdiği macOS ayarlarını eski haline getirir.", "将 Tunluk 更改过的 macOS 设置恢复到更改前的状态。")) {
                    Button(L("Reset all", "Hepsini sıfırla")) { vm.resetAppearance() }
                        .buttonStyle(SettingsButton())
                        .disabled(!systemCustomized)
                }
                if let error = vm.appearanceError {
                    SInfoRow(error, warning: true)
                } else if let notice = vm.appearanceNotice {
                    SInfoRow(notice)
                }
            }
        }
    }

    private var systemCustomized: Bool {
        if #available(macOS 26, *) { return vm.tiledMarginsCustomized || vm.cornerRadiusCustomized }
        return vm.tiledMarginsCustomized
    }


    // MARK: Excluded apps

    private var excludedPage: some View {
        SGroup(L("Excluded apps", "Hariç tutulan uygulamalar"),
               help: L("Exclusions override snapping and middle-button scrolling. Removing an exclusion restores the saved scrolling rule.",
                       "Hariç tutulan uygulamalarda yerleştirme ve orta tuşla kaydırma çalışmaz. Listeden çıkarınca kayıtlı kaydırma kuralı yeniden geçerli olur.",
                       "排除的应用不使用贴靠和中键滚动。取消排除后将恢复已保存的滚动规则。")) {
            appRows(vm.excluded, empty: L("No excluded apps", "Hiçbir uygulama hariç tutulmadı")) { vm.remove($0) }
            SAddRow(label: L("Exclude an app", "Uygulamayı hariç tut", "排除应用")) { vm.addApp() }
        }
    }

    /// Shared app list rows (name, bundle id as help, remove button) with an empty-state line.
    @ViewBuilder
    private func appRows(_ ids: [String], empty: String, remove: @escaping (String) -> Void) -> some View {
        if ids.isEmpty {
            SInfoRow(empty)
        } else {
            ForEach(ids, id: \.self) { id in
                let name = SettingsViewModel.displayName(for: id)
                let overridden = vm.excluded.contains(id) && vm.middleScrollApps.contains(id)
                SRow(name, help: overridden ? L("Excluded · Always on suspended", "Hariç tutuldu · Her zaman açık kuralı askıda", "已排除 · 始终启用规则已暂停") : (name != id ? id : nil)) {
                    Button { remove(id) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help(L("Remove from list", "Listeden kaldır"))
                        .accessibilityLabel(L("Remove \(name)", "\(name) uygulamasını kaldır", "移除 \(name)"))
                }
            }
        }
    }

    // MARK: About

    private var aboutPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            SGroup {
                VStack(spacing: 8) {
                    Image(nsImage: appLogo ?? NSApp.applicationIconImage)
                        .resizable().scaledToFit().frame(width: 80, height: 80)
                    Text(L("Tunluk", "Tunluk")).font(BrandFont.wordmark(22))
                    Text(L("Version \(version)", "Sürüm \(version)", "版本 \(version)")).foregroundColor(settingsHelp)
                    Text(L("Drag windows to a screen edge to snap them into place.", "Pencereleri ekran kenarına sürükleyerek yerleştir."))
                        .multilineTextAlignment(.center).foregroundColor(settingsHelp)
                    Text(L("Made by AliK", "AliK tarafından yapıldı.")).font(BrandFont.text(12)).foregroundColor(settingsHelp)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            }

            SGroup(L("Danger zone", "Tehlikeli bölge"), danger: true) {
                SRow(L("Uninstall Tunluk", "Tunluk’u kaldır"),
                     help: L("Only files moved to the Trash can be recovered. Restoring the app won’t restore settings, login items or permissions.",
                             "Yalnızca Çöp Sepeti’ne taşınan dosyalar geri alınabilir. Uygulamayı geri almak ayarları, giriş öğesini veya izinleri geri getirmez.")) {
                    Button(L("Uninstall…", "Kaldır…"), role: .destructive) { Uninstaller.confirmAndRun() }
                        .buttonStyle(SettingsButton(danger: true))
                }
            }
        }
    }
}

// MARK: - Row / card system

/// Appearance-aware colour: `light` in Aqua, `dark` in Dark Aqua (resolved when drawn, so it follows the system).
func sAdaptive(_ light: NSColor, _ dark: NSColor) -> Color {
    Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    }))
}
/// Tint that is white at `a` on dark and black at roughly the same strength on light (hairlines, fills, secondary text).
func sInk(_ a: Double) -> Color {
    sAdaptive(NSColor(white: 0, alpha: min(1, a * 0.9)), NSColor(white: 1, alpha: a))
}
private func sGrey(light: CGFloat, dark: CGFloat) -> Color { sAdaptive(NSColor(white: light, alpha: 1), NSColor(white: dark, alpha: 1)) }

#if tunluk_dev
/// Dev-only: tunluk_render_appearance=light|dark forces the render appearance (default: system).
func devRenderAppearance() -> NSAppearance? {
    switch ProcessInfo.processInfo.environment["tunluk_render_appearance"] {
    case "light": return NSAppearance(named: .aqua)
    case "dark": return NSAppearance(named: .darkAqua)
    default: return nil
    }
}
#endif

private let settingsSilver = sGrey(light: 0.20, dark: 0.773)
private let settingsHelp = sAdaptive(NSColor(white: 0, alpha: 0.58), NSColor(white: 1, alpha: 0.62))
private let settingsDanger = sAdaptive(NSColor(red: 0.80, green: 0.17, blue: 0.15, alpha: 1), NSColor(red: 1.0, green: 0.42, blue: 0.40, alpha: 1))
private let settingsCard = sAdaptive(NSColor.white, NSColor(white: 1, alpha: 0.06))
private let settingsCardShadow = sAdaptive(NSColor(white: 0, alpha: 0.06), NSColor.clear)
private let settingsInset = sGrey(light: 0.945, dark: 0.13)
// Off switch outline: at least 3:1 against both the light card and the track (dark value unchanged).
private let settingsSwitchOffLine = sAdaptive(NSColor(white: 0, alpha: 0.52), NSColor(white: 1, alpha: 0.25))

private extension View {
    /// Dimmed and non-interactive when `off`.
    func dimmed(_ off: Bool) -> some View {
        self.disabled(off).opacity(off ? 0.4 : 1)
    }

    /// Common trailing width for popups and segmented controls (label left, control right).
    func controlWidth() -> some View {
        self.frame(width: 264, alignment: .trailing)
    }

    /// Hairline separator inset from the leading edge (used by custom rows).
    func settingsRowTopLine() -> some View {
        overlay(alignment: .top) {
            Rectangle().fill(sInk(0.10)).frame(height: 0.5).padding(.leading, 14)
        }
    }
}

/// Small uppercase header, optional one-line help, then the card holding the rows.
private struct SGroup<Content: View>: View {
    let title: String?
    let help: String?
    let danger: Bool
    let content: Content

    init(_ title: String? = nil, help: String? = nil, danger: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.help = help
        self.danger = danger
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title.uppercased(with: Locale(identifier: AppLanguage.current == .tr ? "tr" : "en_US")))
                    .font(BrandFont.text(11, .semibold))
                    .foregroundColor(danger ? settingsDanger : sGrey(light: 0.39, dark: 0.70))
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            if let help {
                Text(help)
                    .font(BrandFont.text(12))
                    .foregroundColor(settingsHelp)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            VStack(spacing: 0) { content }
                .padding(.top, -0.5)   // hides the first row's separator
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(settingsCard))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(danger ? settingsDanger.opacity(0.45) : sInk(0.10), lineWidth: 1))
                .shadow(color: settingsCardShadow, radius: 2, y: 1)
        }
    }
}

/// ~36 pt row: label (13) with its own help (12) beneath, control trailing.
private struct SRow<Trailing: View>: View {
    let label: String
    let help: String?
    let trailing: Trailing

    init(_ label: String, help: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.label = label
        self.help = help
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(BrandFont.text(13)).fixedSize(horizontal: false, vertical: true)
                if let help {
                    Text(help)
                        .font(BrandFont.text(12))
                        .foregroundColor(settingsHelp)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(minHeight: 36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .settingsRowTopLine()
    }
}

private struct SToggleRow: View {
    let label: String
    let help: String?
    let isOn: Binding<Bool>

    init(_ label: String, help: String? = nil, isOn: Binding<Bool>) {
        self.label = label
        self.help = help
        self.isOn = isOn
    }

    var body: some View {
        Toggle(label, isOn: isOn)
            .toggleStyle(SilverSwitchStyle(label: label, help: help))
    }
}

/// Full-width line of secondary text (notes, warnings, empty states).
private struct SInfoRow: View {
    let text: String
    let warning: Bool

    init(_ text: String, warning: Bool = false) {
        self.text = text
        self.warning = warning
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if warning {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(settingsSilver)
            }
            Text(text)
                .font(BrandFont.text(12))
                .foregroundColor(warning ? sInk(0.85) : settingsHelp)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .settingsRowTopLine()
    }
}

/// Permission row: status icon + label + help; "Open System Settings" when not granted.
private struct SStatusRow: View {
    let label: String
    let help: String
    let allowed: Bool
    var limited = false
    var manage = false
    let action: () -> Void

    var body: some View {
        SRow(label, help: help) {
            if allowed {
                Label(manage && Permissions.scopeUnavailable ? L("Check access", "İzni kontrol et", "检查权限") : limited ? L("Selected apps", "Seçili uygulamalar", "所选应用") : L("Allowed", "İzin verildi"), systemImage: (limited || (manage && Permissions.scopeUnavailable)) ? "circle.lefthalf.filled" : "checkmark.circle.fill")
                    .font(BrandFont.text(12))
                    .foregroundColor(settingsSilver)
                if manage {
                    Button(L("Manage", "Yönet", "管理"), action: action).buttonStyle(SettingsButton())
                }
            } else {
                HStack(spacing: 10) {
                    Label(L("Not allowed", "İzin verilmedi"), systemImage: "exclamationmark.circle.fill")
                        .font(BrandFont.text(12))
                        .foregroundColor(settingsHelp)
                    Button(manage ? L("Choose Apps…", "Uygulama Seç…", "选择应用…")
                                  : L("Open System Settings", "Sistem Ayarları’nı aç", "打开系统设置"), action: action)
                        .buttonStyle(SettingsPrimaryButton())
                }
            }
        }
    }
}

/// Right-aligned "+ Add app" row closing an app list.
private struct SAddRow: View {
    let label: String
    let action: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(L("+ Add app", "+ Uygulama ekle"), action: action)
                .accessibilityLabel(Text(label))
                .buttonStyle(SettingsButton())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(minHeight: 36)
        .settingsRowTopLine()
    }
}

/// Silver when on, dark outline when off; unmistakable at a glance.
private struct SilverSwitchStyle: ToggleStyle {
    let label: String
    let help: String?

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            SRow(label, help: help) {
                SilverSwitch(isOn: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// The one switch drawing, shared by Settings and the setup wizard.
struct SilverSwitch: View {
    let isOn: Bool

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? settingsSilver : sInk(0.12))
                .overlay(Capsule().strokeBorder(isOn ? Color.clear : settingsSwitchOffLine, lineWidth: 1))
            Circle()
                .fill(isOn ? sGrey(light: 1, dark: 0.10) : sGrey(light: 0.45, dark: 0.72))
                .padding(3)
        }
        .frame(width: 38, height: 22)
        .animation(.easeOut(duration: 0.12), value: isOn)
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
            let color = GraphicsContext.Shading.color(sGrey(light: 0.2, dark: 0.86))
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

/// Quiet outlined button; the disabled state stays legible but clearly dimmer.
private struct SettingsButton: ButtonStyle {
    var danger = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        let tint = danger ? settingsDanger : settingsSilver
        configuration.label
            .font(BrandFont.text(12))
            .foregroundStyle(danger ? settingsDanger : (isEnabled ? sGrey(light: 0.12, dark: 0.92) : sGrey(light: 0.6, dark: 0.5)))
            .padding(.horizontal, 12)
            .frame(minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(sAdaptive(NSColor(white: 1, alpha: isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.5),
                                NSColor(white: 1, alpha: isEnabled ? (configuration.isPressed ? 0.06 : 0.10) : 0.04))))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(tint.opacity(isEnabled ? 0.45 : 0.25), lineWidth: 1))
            .contentShape(Rectangle())
    }
}

private struct SettingsPrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BrandFont.text(12, .semibold))
            .foregroundStyle(sGrey(light: 1, dark: 0))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(sGrey(light: 0.08, dark: 1).opacity(configuration.isPressed ? 0.78 : 1), in: Capsule())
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
        HStack(spacing: 10) {
            panel(L("Edge detection", "Kenar algılama")) {
                ZStack(alignment: .leading) {
                    screenFrame
                    RoundedRectangle(cornerRadius: 3)
                        .fill(settingsSilver.opacity(0.28))
                        .frame(width: edgeWidth, height: 40)
                        .padding(.leading, 4)
                    Rectangle().fill(settingsSilver).frame(width: 2, height: 40)
                        .padding(.leading, 4)
                }
            }
            panel(L("Window gap", "Pencere boşluğu")) {
                ZStack {
                    screenFrame
                    HStack(spacing: tileGap) { tile; tile }
                        .padding(.horizontal, 7).padding(.top, 12).padding(.bottom, 6)
                }
            }
            panel(L("Bottom edge", "Alt kenar")) {
                ZStack {
                    screenFrame
                    HStack(spacing: 3) {
                        ForEach(0..<(bottomThirds ? 3 : 0), id: \.self) { _ in tile }
                    }
                    .padding(.horizontal, 7).padding(.top, 12).padding(.bottom, 6)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Snapping preview", "Yerleştirme önizlemesi"))
    }

    private func panel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(BrandFont.text(12, .medium)).lineLimit(1).minimumScaleFactor(0.85)
            content().frame(height: 56)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(settingsCard))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(sInk(0.10), lineWidth: 1))
        .shadow(color: settingsCardShadow, radius: 2, y: 1)
    }

    private var screenFrame: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(settingsInset)
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: 1).fill(sInk(0.18))
                    .frame(height: 4).padding(.horizontal, 5).padding(.top, 4)
            }
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(sInk(0.22), lineWidth: 1))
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

    // A miniature of the real switcher panel: window thumbnails at their own proportions, first one selected.
    private let windows: [(w: CGFloat, h: CGFloat, title: String)] = [
        (64, 42, "Safari"), (34, 42, "Notes"), (56, 42, "Finder"), (48, 42, "Mail")
    ]

    var body: some View {
        let k = size.scale
        HStack(alignment: .bottom, spacing: 8 * k) {
            ForEach(windows.indices, id: \.self) { i in
                let selected = i == 0
                VStack(spacing: 4 * k) {
                    MiniWindow(selected: selected)
                        .frame(width: windows[i].w * k, height: windows[i].h * k)
                    Text(windows[i].title)
                        .font(BrandFont.text(8 * k))
                        .foregroundStyle(selected ? settingsSilver : settingsHelp)
                        .lineLimit(1)
                }
                .padding(4 * k)
                .background(RoundedRectangle(cornerRadius: 6 * k)
                    .fill(selected ? sInk(0.12) : .clear))
            }
        }
        .padding(.horizontal, 12 * k).padding(.vertical, 9 * k)
        .background(RoundedRectangle(cornerRadius: 12 * k).fill(sAdaptive(NSColor(white: 0.94, alpha: 1), NSColor(white: 0, alpha: 0.55))))
        .overlay(RoundedRectangle(cornerRadius: 12 * k).strokeBorder(sInk(0.12), lineWidth: 0.5))
        .frame(maxWidth: .infinity)
        .frame(height: 104)
        .animation(.easeOut(duration: 0.2), value: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Window switcher size preview: \(size.title)", "Pencere değiştirici boyut önizlemesi: \(size.title)", "窗口切换器大小预览，\(size.title)"))
    }

    private struct MiniWindow: View {
        let selected: Bool
        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in Circle().fill(sInk(0.25)).frame(width: 3, height: 3) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 3).frame(height: 7)
                .background(sInk(0.10))
                Rectangle().fill(sInk(selected ? 0.16 : 0.07))
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3)
                .strokeBorder(selected ? settingsSilver : sInk(0.15), lineWidth: selected ? 1.2 : 0.5))
        }
    }
}

// MARK: - macOS System previews

/// Two windows tiled side by side on a mini screen; the gap and inset spring open and closed with the toggle.
private struct TilingMarginsPreview: View {
    let margins: Bool

    var body: some View {
        let gap: CGFloat = margins ? 8 : 0
        HStack(spacing: gap) {
            MiniAppWindow(radius: margins ? 5 : 2)
            MiniAppWindow(radius: margins ? 5 : 2)
        }
        .padding(gap)
        .frame(width: 220, height: 112)
        .background(RoundedRectangle(cornerRadius: 8).fill(sAdaptive(NSColor(white: 0.93, alpha: 1), NSColor(white: 0, alpha: 0.45))))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(sInk(0.12), lineWidth: 0.5))
        .frame(maxWidth: .infinity)
        .animation(.spring(response: 0.42, dampingFraction: 0.78), value: margins)
        .accessibilityHidden(true)
    }
}

/// A miniature window whose corner radius springs to the slider value.
private struct CornerRadiusPreview: View {
    let radius: CGFloat

    var body: some View {
        MiniAppWindow(radius: radius, prominent: true)
            .frame(width: 96, height: 68)
            .animation(.spring(response: 0.32, dampingFraction: 0.72), value: radius)
            .accessibilityHidden(true)
    }
}

private struct MiniAppWindow: View {
    var radius: CGFloat
    var prominent = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Circle().fill(Color(red: 1, green: 0.37, blue: 0.34).opacity(0.85))
                Circle().fill(Color(red: 1, green: 0.74, blue: 0.18).opacity(0.85))
                Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25).opacity(0.85))
                Spacer(minLength: 0)
            }
            .frame(height: 5)
            .padding(.horizontal, max(5, radius * 0.45)).padding(.vertical, 4)
            .background(sInk(0.10))
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(sInk(0.14)).frame(height: 3)
                Capsule().fill(sInk(0.10)).frame(width: 30, height: 3)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, max(6, radius * 0.45)).padding(.top, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(sAdaptive(NSColor.white, NSColor(white: 1, alpha: prominent ? 0.08 : 0.06)))
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(settingsSilver.opacity(prominent ? 0.7 : 0.35), lineWidth: prominent ? 1.2 : 0.75))
    }
}
