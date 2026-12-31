import AppKit
import ApplicationServices
import ServiceManagement
import TunlukCore
import TunlukFront

enum Permissions {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    // A global trust check can succeed with access to a single app on macOS 27.3.
    // Query on demand. Users may change the scope without restarting Tunluk.
    static var isLimited: Bool { isTrusted && TunlukControlScope(nil) == 0 }
    // Only SDK support is constant. Never cache a permission decision.
    static let scopeUnavailable: Bool = {
        if #available(macOS 27.3, *) { return TunlukControlScope(nil) < 0 }
        return false
    }()

    static func canControl(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return canControl(app)
    }

    static func canControl(_ app: NSRunningApplication) -> Bool {
        if TunlukControlScope(nil) == 1 { return true }   // all-apps grant
        let scope = app.bundleIdentifier.map { TunlukControlScope($0) } ?? TunlukControlScope(nil)
        // Older SDKs retain normal AX enforcement. Don't intercept shortcuts
        // when the running system has per-app grants we cannot query.
        return scope < 0 ? isTrusted : scope == 1
    }

    static func openAccessibilitySettings() {
        PermissionHelper.shared.request(.accessibility)
    }

    static func openDesktopAndDockSettings() {
        open("x-apple.systempreferences:com.apple.Desktop-Settings.extension")
    }

    private static func open(_ s: String) {
        if let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }
}

/// macOS 15+ has its own drag-to-edge tiling which would fight with ours.
/// This conflict check only reads the native edge-tiling preferences.
/// Key names are from public user reports, not Apple docs (see RESEARCH.md).
enum NativeTiling {
    static var edgeTilingProbablyOn: Bool {
        guard #available(macOS 15, *) else { return false }
        return bool("EnableTilingByEdgeDrag", default: true) || bool("EnableTopTilingByEdgeDrag", default: true)
    }

    private static func bool(_ key: String, default d: Bool) -> Bool {
        let v = CFPreferencesCopyAppValue(key as CFString, "com.apple.WindowManager" as CFString)
        return (v as? Bool) ?? d
    }
}

/// User-level macOS appearance preferences. These keys are not documented APIs;
/// the controls must never claim that every app or macOS release honors them.
enum SystemWindowAppearance {
    private static let marginKey = "EnableTiledWindowMargins" as CFString
    private static let radiusKey = "NSConvolutionOverride1" as CFString
    private static let windowManager = "com.apple.WindowManager" as CFString
    /// Set once Tunluk has written the setting, so uninstall resets only what Tunluk changed.
    private static let wroteMargins = "wroteTiledMargins"
    private static let wroteRadius = "wroteCornerRadius"
    /// macOS value before Tunluk's first write: "on", "off" or "absent".
    private static let originalMargins = "originalTiledMargins"

    static var uninstalling = false

    static func canRestore(_ id: SystemSettingID) -> Bool {
        !uninstalling && SystemSettingRestore.candidate(id, store: Store()) != nil
    }

    static func name(_ id: SystemSettingID) -> String {
        id == .tiledMargins ? L("Tiled window margins", "Döşenmiş pencere boşlukları", "平铺窗口间距")
            : L("Window corner radius", "Pencere köşe yarıçapı", "窗口圆角半径")
    }

    private static func describe(_ value: SettingValue?) -> String {
        switch value {
        case nil: return L("Key absent", "Anahtar yok", "键不存在")
        case .bool(let on)?: return on ? L("On", "Açık", "开") : L("Off", "Kapalı", "关")
        case .number(let n)?: return String(n)
        }
    }

    @MainActor
    static func restore(_ ids: [SystemSettingID]) -> [(id: SystemSettingID, outcome: SettingRestoreOutcome)] {
        ids.map { id in
            let outcome = SystemSettingRestore.restore(id, store: Store()) { review in
                let alert = NSAlert()
                alert.messageText = name(id)
                alert.informativeText = L("Tunluk could not verify its previous change. Current value: \(describe(review.current)). Restore to \(describe(review.target))?",
                                          "Tunluk önceki değişikliği doğrulayamadı. Şu anki değer: \(describe(review.current)). Geri yüklenecek değer: \(describe(review.target)).",
                                          "Tunluk 无法验证此前的更改。当前值：\(describe(review.current))。要恢复为 \(describe(review.target)) 吗？")
                alert.addButton(withTitle: L("Keep current", "Mevcut değeri koru", "保留当前值"))
                alert.addButton(withTitle: L("Restore", "Geri yükle", "恢复"))
                switch alert.runModal() {
                case .alertFirstButtonReturn: return false
                case .alertSecondButtonReturn: return true
                default: return nil
                }
            }
            if outcome == .leftUserChanged, Store().record(id) != nil { return (id, .leftUnverifiable) }
            return (id, outcome)
        }
    }

    /// UserDefaults-backed record: "wrote…" flag, "original…" and "written…" texts (absent key = unknown).
    private struct Store: SystemSettingStore {
        private func keys(_ id: SystemSettingID) -> (wrote: String, original: String, written: String, accepted: String, oldPrevious: String) {
            switch id {
            case .tiledMargins: return (wroteMargins, originalMargins, "writtenTiledMargins", "acceptedWrittenTiledMargins", "previousWrittenTiledMargins")
            case .cornerRadius: return (wroteRadius, "originalCornerRadius", "writtenCornerRadius", "acceptedWrittenCornerRadius", "previousWrittenCornerRadius")
            }
        }
        func read(_ id: SystemSettingID) -> SettingValue? {
            switch id {
            case .tiledMargins: return tiledMargins.map { .bool($0) }
            case .cornerRadius: return cornerRadius.map { .number($0) }
            }
        }
        func write(_ id: SystemSettingID, _ value: SettingValue?) throws {
            try requireKnownType(id)
            switch (id, value) {
            case (.tiledMargins, .bool(let b)?): try rawSetMargins(b)
            case (.tiledMargins, nil): try rawSetMargins(nil)
            case (.cornerRadius, .number(let n)?): try rawSetRadius(n)
            case (.cornerRadius, nil): try rawSetRadius(nil)
            default: throw AppearancePreferenceError.writeFailed
            }
        }
        func record(_ id: SystemSettingID) -> SettingRecord? {
            let k = keys(id), d = UserDefaults.standard
            guard d.bool(forKey: k.wrote) else { return nil }
            return SettingRecord(originalText: d.string(forKey: k.original), writtenText: d.string(forKey: k.written),
                                 acceptedWrittenText: d.string(forKey: k.accepted) ?? d.string(forKey: k.oldPrevious),
                                 verified: d.bool(forKey: k.wrote + "Verified"))
        }
        func setRecord(_ id: SystemSettingID, _ record: SettingRecord?) {
            let k = keys(id), d = UserDefaults.standard
            d.removeObject(forKey: k.wrote + "Verified")
            d.set(record != nil, forKey: k.wrote)
            // Unknown fields and a removed record must not leave stale texts behind.
            if let t = record?.originalText { d.set(t, forKey: k.original) } else { d.removeObject(forKey: k.original) }
            if let t = record?.writtenText { d.set(t, forKey: k.written) } else { d.removeObject(forKey: k.written) }
            if let t = record?.acceptedWrittenText { d.set(t, forKey: k.accepted) } else { d.removeObject(forKey: k.accepted) }
            if record?.verified == true { d.set(true, forKey: k.wrote + "Verified") }
            d.removeObject(forKey: k.oldPrevious)   // dev-build key, superseded by `accepted`
        }
    }

    private static func stored(_ id: SystemSettingID) -> Any? {
        switch id {
        case .tiledMargins:
            return CFPreferencesCopyValue(marginKey, windowManager, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        case .cornerRadius:
            return CFPreferencesCopyValue(radiusKey, kCFPreferencesAnyApplication,
                                          kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
    }

    /// Overwriting a value of an unexpected type would lose it: it could not be restored.
    private static func requireKnownType(_ id: SystemSettingID) throws {
        guard id.parse(stored(id)) != nil else { throw AppearancePreferenceError.unexpectedType }
    }

    static var tiledMargins: Bool? {
        if case .bool(let on)?? = SystemSettingID.tiledMargins.parse(stored(.tiledMargins)) { return on }
        return nil
    }

    static var cornerRadius: Double? {
        if case .number(let n)?? = SystemSettingID.cornerRadius.parse(stored(.cornerRadius)) { return n }
        return nil
    }

    static func setTiledMargins(_ value: Bool?) throws {
        try track(.tiledMargins, written: value.map { .bool($0) })
    }

    static func setCornerRadius(_ value: Double?) throws {
        if let value, (!value.isFinite || !(0.01...40).contains(value)) {
            throw AppearancePreferenceError.invalidRadius
        }
        try track(.cornerRadius, written: value.map { .number($0) })
    }

    private static func track(_ id: SystemSettingID, written: SettingValue?) throws {
        guard !uninstalling else { throw AppearancePreferenceError.writeFailed }
        try requireKnownType(id)
        try SystemSettingRestore.write(id, written, store: Store())
    }

    private static func rawSetMargins(_ value: Bool?) throws {
        CFPreferencesSetValue(marginKey, value as CFPropertyList?, windowManager,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(windowManager, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
              tiledMargins == value else { throw AppearancePreferenceError.writeFailed }
    }

    private static func rawSetRadius(_ value: Double?) throws {
        CFPreferencesSetValue(radiusKey, value.map { NSNumber(value: $0) } as CFPropertyList?,
                              kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
              cornerRadius == value else { throw AppearancePreferenceError.writeFailed }
    }
}

enum AppearancePreferenceError: LocalizedError {
    case invalidRadius, writeFailed, unexpectedType

    var errorDescription: String? {
        switch self {
        case .invalidRadius: return L("Enter a corner radius between 0.01 and 40.", "Köşe değeri 0,01 ile 40 arasında olmalı.")
        case .writeFailed: return L("Couldn’t save or verify the macOS setting.", "macOS ayarı kaydedilemedi veya doğrulanamadı.")
        case .unexpectedType: return L("This macOS setting holds a value Tunluk can’t restore, so it was left unchanged.",
                                       "Bu macOS ayarında Tunluk’un geri yükleyemeyeceği bir değer var; değiştirilmedi.",
                                       "此 macOS 设置的值 Tunluk 无法恢复，因此未作更改。")
        }
    }
}

/// Force Touch trackpad feedback when a snap zone is entered or changes.
enum Haptics {
    static func tick(force: Bool = false) {
        let s = Settings.shared
        guard force || s.hapticEnabled else { return }
        let pattern: NSHapticFeedbackManager.FeedbackPattern
        switch s.hapticPattern {
        case 0: pattern = .alignment
        case 1: pattern = .generic
        default: pattern = .levelChange
        }
        // Lands with the frame that shows the preview, not ahead of it.
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .drawCompleted)
    }
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

enum DisplayManager {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// All displays in the global top-left coordinate space.
    static func displays() -> [DisplayInfo] {
        let h = primaryHeight
        return NSScreen.screens.map { s in
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return DisplayInfo(id: id,
                               frame: Geometry.flip(s.frame, primaryHeight: h),
                               visibleFrame: Geometry.flip(s.visibleFrame, primaryHeight: h))
        }
    }
}

/// Persists snap records so "shrink on drag" survives app restarts.
enum RestorePersistence {
    private static let key = "restoreSnapshot"   // old "restoreRecords" (no boot time) is ignored

    /// Seconds since epoch of the last boot (sysctl kern.boottime, public API).
    static func bootTime() -> Int64? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return nil }
        return Int64(tv.tv_sec)
    }

    static func load() -> [RestoreStore.Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let snap = try? JSONDecoder().decode(RestoreSnapshot.self, from: data) else { return [] }
        return snap.validEntries(currentBootTime: bootTime())
    }

    static func save(_ entries: [RestoreStore.Entry]) {
        let snap = RestoreSnapshot(bootTime: bootTime(), entries: entries)
        guard let data = try? JSONEncoder().encode(snap) else { return }
        UserDefaults.standard.set(data, forKey: key)
        UserDefaults.standard.removeObject(forKey: "restoreRecords")
    }
}

final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    private func value<T>(_ key: String, _ fallback: T) -> T { d.object(forKey: key) as? T ?? fallback }

    var enabled: Bool {
        get { value("enabled", true) }
        set {
            d.set(newValue, forKey: "enabled")
            if newValue { pausedUntil = nil }   // switching on by hand ends any pause
        }
    }
    /// Absolute end of a timed pause; only meaningful while `enabled` is false.
    var pausedUntil: Date? {
        get { d.object(forKey: "pausedUntil") as? Date }
        set { if let newValue { d.set(newValue, forKey: "pausedUntil") } else { d.removeObject(forKey: "pausedUntil") } }
    }
    func pause(until date: Date) {
        enabled = false
        pausedUntil = date
    }
    var triggerDistance: Double {
        get {
            let stored = value("triggerDistance", 30.0)
            let presets: [Double] = [3, 15, 30, 45]
            let nearest = presets.min { abs($0 - stored) < abs($1 - stored) } ?? 30
            if nearest != stored { d.set(nearest, forKey: "triggerDistance") }
            return nearest
        }
        set { d.set(newValue, forKey: "triggerDistance") }
    }
    var adaptive: Bool {
        get { value("adaptive", false) }
        set { d.set(newValue, forKey: "adaptive") }
    }
    var bottomEdgeSnaps: Bool {
        get { value("bottomEdgeSnaps", true) }
        set { d.set(newValue, forKey: "bottomEdgeSnaps") }
    }
    var gap: Double {
        get { value("gap", 4.0) }
        set { d.set(newValue, forKey: "gap") }
    }
    var restoreOnDrag: Bool {
        get { value("restoreOnDrag", true) }
        set { d.set(newValue, forKey: "restoreOnDrag") }
    }
    var hapticEnabled: Bool {
        get { value("hapticEnabled", true) }
        set { d.set(newValue, forKey: "hapticEnabled") }
    }
    /// 0 = hafif (.alignment), 1 = orta (.generic), 2 = belirgin (.levelChange)
    var hapticPattern: Int {
        get { value("hapticPattern", 2) }
        set { d.set(newValue, forKey: "hapticPattern") }
    }
    var snapAssistEnabled: Bool {
        get { value("snapAssistEnabled", true) }
        set { d.set(newValue, forKey: "snapAssistEnabled") }
    }
    var keyboardTiling: Bool {
        get { value("keyboardTiling", false) }
        set { d.set(newValue, forKey: "keyboardTiling") }
    }
    var fillRemaining: Bool {
        get { value("fillRemaining", true) }
        set { d.set(newValue, forKey: "fillRemaining") }
    }
    var linkedResize: Bool {
        get { value("linkedResize", true) }
        set { d.set(newValue, forKey: "linkedResize") }
    }
    /// Sticky display edge (beta): slow drags pause at the seam between displays; fast drags pass through.
    var stickyDisplayEdge: Bool {
        get { value("stickyDisplayEdge", false) }
        set { d.set(newValue, forKey: "stickyDisplayEdge") }
    }
    var snapBarEnabled: Bool {
        get { value("snapBarEnabled", true) }
        set { d.set(newValue, forKey: "snapBarEnabled") }
    }
    var middleScrollEnabled: Bool {
        get { value("middleScrollEnabled", true) }
        set { d.set(newValue, forKey: "middleScrollEnabled") }
    }
    /// Multiplier for middle-button scrolling speed.
    var middleScrollSpeed: Double {
        get { min(max(value("middleScrollSpeed", 1.0), 0.25), 3) }
        set { d.set(newValue, forKey: "middleScrollSpeed") }
    }
    /// Apps where middle-button scrolling is always on, skipping the built-in deny checks. Chosen by the user.
    var middleScrollApps: [String] {
        get { value("middleScrollApps", [String]()) }
        set { d.set(newValue, forKey: "middleScrollApps") }
    }
    /// Apps where middle-button scrolling never runs. Chosen by the user.
    var middleScrollNeverApps: [String] {
        get { value("middleScrollNeverApps", [String]()) }
        set { d.set(newValue, forKey: "middleScrollNeverApps") }
    }
    var excludedBundleIDs: [String] {
        get { value("excludedBundleIDs", [String]()) }
        set { d.set(newValue, forKey: "excludedBundleIDs") }
    }

    func edgeConfig() -> EdgeConfig {
        var c = EdgeConfig()
        c.triggerDistance = CGFloat(triggerDistance)
        c.releaseDistance = CGFloat(triggerDistance) + 15
        c.sharedEdgeMargin = 40   // wide band so the preview reliably shows at a seam
        c.sharedEdgeRelease = c.sharedEdgeMargin + 15
        c.adaptive = adaptive
        c.bottomEdgeSnaps = bottomEdgeSnaps
        return c
    }
}

/// Switches Tunluk back on when a timed pause ends: timer while running, and a check at launch and after wake.
final class PauseController: NSObject {
    private let settings: Settings
    private var timer: Timer?

    init(settings: Settings) {
        self.settings = settings
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(sync), name: NSWorkspace.didWakeNotification, object: nil)
        UserDefaults.standard.addObserver(self, forKeyPath: "pausedUntil", options: [], context: nil)
        sync()
    }

    deinit {
        UserDefaults.standard.removeObserver(self, forKeyPath: "pausedUntil")
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if keyPath == "pausedUntil" { DispatchQueue.main.async { [weak self] in self?.sync() } }
        else { super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context) }
    }

    @objc func sync() {
        timer?.invalidate(); timer = nil
        guard let until = settings.pausedUntil else { return }
        if settings.enabled { settings.pausedUntil = nil; return }
        if MenuState.pauseExpired(pausedUntil: until, now: Date()) {
            settings.enabled = true   // also clears pausedUntil
            logger.info("pause ended, Tunluk re-enabled")
            return
        }
        let t = Timer(fire: until, interval: 0, repeats: false) { [weak self] _ in self?.sync() }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
