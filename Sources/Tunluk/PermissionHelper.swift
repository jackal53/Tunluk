import AppKit
import ApplicationServices
import SwiftUI
import TunlukFront
import UniformTypeIdentifiers

enum PermissionCopy {
    // The per-app picker could not be completed on a real macOS 27.3.1 Mac, while the classic
    // all-apps request works there. Keep the classic flow until per-app selection is verified.
    static var modern: Bool { false }

    static var controlTitle: String {
        modern ? L("App control", "Uygulama denetimi", "应用控制")
               : L("Accessibility", "Erişilebilirlik")
    }

    static var screenTitle: String {
        if #available(macOS 14, *) {
            return L("Screen & System Audio Recording", "Ekran ve Sistem Sesi Kaydı", "录屏与系统录音")
        }
        return L("Screen Recording", "Ekran Kaydı")
    }

    static var controlHelp: String {
        L("Choose the apps whose windows you want to manage. macOS requests control of those apps.",
          "Pencerelerini yönetmek istediğin uygulamaları seç. macOS bu uygulamaları denetlemek için izin ister.",
          "选择要管理窗口的应用。macOS 会请求控制这些应用的权限。")
    }

    static var settings: String {
        L("Open System Settings", "Sistem Ayarları’nı aç", "打开系统设置")
    }

    static var screenHelp: String {
        L("Optional for window previews. Audio-only access won’t show previews. Tunluk never captures audio.",
          "Pencere önizlemeleri için isteğe bağlıdır. Yalnızca ses izni yeterli olmaz. Tunluk ses kaydetmez.",
          "窗口预览需要屏幕权限，可跳过。仅允许录音无法显示预览。Tunluk 不采集音频。")
    }

    static var scopeWarning: String {
        L("Update Tunluk to check app access", "Uygulama izinlerini görmek için Tunluk’u güncelle", "请更新 Tunluk 以检查应用权限")
    }

    static var limited: String {
        L("Access to selected apps", "Seçilen uygulamalara erişim", "仅限所选应用")
    }
}

final class PermissionHelper {
    enum Kind { case accessibility, screenRecording }
    static let shared = PermissionHelper()

    private var onboardingGuide = false
    func dismissOnboardingGuide() {
        if onboardingGuide { close() }
    }

    private var panel: NSPanel?
    private var timer: Timer?
    private var kind: Kind = .accessibility
    private var granted = false
    private var closeTask: DispatchWorkItem?

    private var selecting = false
    private var requestedIDs: [String] = []

    private init() {}

    static func openControlSettings() {
        openPane(.accessibility)
    }

    private static func openPane(_ kind: Kind) {
        let pane = kind == .accessibility ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func chooseApplications(fromOnboarding: Bool) {
        guard !selecting else { return }
        selecting = true
        defer { selecting = false }
        close()
        NSApp.activate(ignoringOtherApps: true)
        if Permissions.isTrusted {
            let alert = NSAlert()
            alert.messageText = PermissionCopy.controlTitle
            let canAdd = Permissions.isLimited
            alert.informativeText = canAdd ? PermissionCopy.controlHelp :
                L("Review Tunluk’s access in Privacy & Security.", "Tunluk’un izinlerini Gizlilik ve Güvenlik’te incele.", "在“隐私与安全性”中检查 Tunluk 的权限。")
            if canAdd { alert.addButton(withTitle: L("Add apps", "Uygulama ekle", "添加应用")) }
            alert.addButton(withTitle: PermissionCopy.settings)
            alert.addButton(withTitle: L("Cancel", "Vazgeç", "取消")).keyEquivalent = "\u{1b}"
            let answer = alert.runModal()
            if answer == (canAdd ? NSApplication.ModalResponse.alertSecondButtonReturn : .alertFirstButtonReturn) {
                Self.openControlSettings()
                return
            }
            guard canAdd, answer == .alertFirstButtonReturn else { return }
        }

        let picker = NSOpenPanel()
        picker.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        picker.allowedContentTypes = [.application]
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = true
        picker.message = PermissionCopy.controlHelp
        picker.prompt = L("Request access", "İzin iste", "请求访问")
        guard picker.runModal() == .OK, !picker.urls.isEmpty else { return }
        var ids: [String] = []
        // Skip Tunluk itself and anything without a usable bundle id instead of rejecting the whole selection.
        for url in picker.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty,
                  id != Bundle.main.bundleIdentifier, !id.contains("*") else { continue }
            if !ids.contains(id) { ids.append(id) }
        }
        guard !ids.isEmpty else {
            let alert = NSAlert()
            alert.messageText = L("Select valid apps other than Tunluk.", "Tunluk dışındaki geçerli uygulamaları seç.", "请选择 Tunluk 以外的有效应用。")
            alert.runModal()
            return
        }
        let result = TunlukRequestControl(ids as CFArray)
        if result == 1 && ids.allSatisfy({ TunlukControlScope($0) == 1 }) { return }
        show(.accessibility, targets: ids, fromOnboarding: fromOnboarding)
    }

    private func registerAccessibility() {
        guard !PermissionCopy.modern else { return }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func request(_ kind: Kind, fromOnboarding: Bool = false) {
        if kind == .accessibility && PermissionCopy.modern { chooseApplications(fromOnboarding: fromOnboarding); return }
        // Register with TCC before opening the matching pane so the app appears in its list.
        switch kind {
        case .accessibility:
            if !Permissions.isTrusted { registerAccessibility() }
        case .screenRecording:
            guard #available(macOS 14, *) else { return }
            guard !CGPreflightScreenCaptureAccess(), !CGRequestScreenCaptureAccess() else { close(); return }
        }
        Self.openPane(kind)
        if kind == .accessibility && Permissions.isTrusted {
            close()
        } else {
            show(kind, fromOnboarding: fromOnboarding)
        }
    }

    private func show(_ kind: Kind, targets: [String] = [], fromOnboarding: Bool = false) {
        close()
        onboardingGuide = fromOnboarding
        requestedIDs = targets
        self.kind = kind
        granted = false
        let size = PermissionPanelView.size
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 600)
        let rect = NSRect(x: area.midX - size.width / 2, y: fromOnboarding ? area.maxY - size.height - 12 : area.minY + 58, width: size.width, height: size.height)
        let panel = NSPanel(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: PermissionPanelView(kind: kind, granted: false,
                                                                         close: { [weak self] in self?.close() },
                                                                         restart: { [weak self] in self?.restart() }).preferredColorScheme(.dark))
        self.panel = panel
        panel.orderFrontRegardless()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func poll() {
        guard panel?.isVisible == true, !granted else { return }
        let allowed: Bool
        if kind == .accessibility && PermissionCopy.modern {
            allowed = !requestedIDs.isEmpty && requestedIDs.allSatisfy { TunlukControlScope($0) == 1 }
        } else {
            allowed = kind == .accessibility ? Permissions.isTrusted : CGPreflightScreenCaptureAccess()
        }
        guard allowed else { return }
        granted = true
        timer?.invalidate()
        timer = nil
        panel?.contentView = NSHostingView(rootView: PermissionPanelView(kind: kind, granted: true,
                                                                           close: { [weak self] in self?.close() },
                                                                           restart: { [weak self] in self?.restart() }).preferredColorScheme(.dark))
        if kind == .accessibility {
            let task = DispatchWorkItem { [weak self] in self?.close() }
            closeTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: task)
        }
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        closeTask?.cancel()
        closeTask = nil
        panel?.close()
        panel = nil
        onboardingGuide = false
        requestedIDs = []
    }

    private func restart() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait until this process has exited, then open the bundle again (path passed as $1, never interpolated).
        process.arguments = ["-c", "while kill -0 \"$2\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"",
                             "tunluk-relaunch", Bundle.main.bundleURL.path, String(ProcessInfo.processInfo.processIdentifier)]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            NSSound.beep()
        }
    }

#if tunluk_dev
    static func renderDebug(to directory: String) throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for (kind, name) in [(Kind.accessibility, "accessibility"), (.screenRecording, "screenrecording")] {
            let view = NSHostingView(rootView: PermissionPanelView(kind: kind, granted: false, close: {}, restart: {}).preferredColorScheme(.dark))
            view.frame = NSRect(origin: .zero, size: PermissionPanelView.size)
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { continue }
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
    }
#endif
}

private struct PermissionPanelView: View {
    static let size = NSSize(width: 448, height: 188)
    let kind: PermissionHelper.Kind
    let granted: Bool
    let close: () -> Void
    let restart: () -> Void

    private var heading: String {
        if granted {
            if kind == .accessibility && Permissions.scopeUnavailable { return PermissionCopy.scopeWarning }
            if kind == .accessibility && Permissions.isLimited { return PermissionCopy.limited }
            return L("Permission granted ✓", "İzin verildi ✓")
        }
        if PermissionCopy.modern {
            return kind == .accessibility ? PermissionCopy.controlTitle : PermissionCopy.screenTitle
        }
        return L("Drag Tunluk into the list", "Tunluk’u listeye sürükle")
    }

    private var instructions: String {
        if kind == .screenRecording {
            if PermissionCopy.modern || granted { return PermissionCopy.screenHelp }
            return L("Drop it in the Screen Recording list (or press + and pick Tunluk in Applications), then turn it on.", "Ekran Kaydı listesine bırak (ya da + ile Uygulamalar’dan Tunluk’u seç), sonra anahtarı aç.", "拖到“屏幕录制”列表中（或点按 + 并在“应用程序”中选择 Tunluk），然后打开对应开关。")
        }
        if PermissionCopy.modern {
            if granted { return PermissionCopy.limited }
            return L("No prompt? In Privacy & Security, review Tunluk and allow only selected apps.",
                     "İstek görünmüyorsa Gizlilik ve Güvenlik’te Tunluk’u bul ve yalnızca seçtiğin uygulamalara izin ver.",
                     "没有提示？请在“隐私与安全性”中检查 Tunluk，仅允许所选应用。")
        }
        return L("Drop it in the Accessibility list (or press + and pick Tunluk in Applications), then turn it on.", "Erişilebilirlik listesine bırak (ya da + ile Uygulamalar’dan Tunluk’u seç), sonra anahtarı aç.", "拖到“辅助功能”列表中（或点按 + 并在“应用程序”中选择 Tunluk），然后打开对应开关。")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                if PermissionCopy.modern || granted {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path))
                        .resizable().frame(width: 56, height: 56)
                } else {
                    DraggableAppIcon().frame(width: 72, height: 72)
                    Image(systemName: "arrow.up.right")
                        .font(BrandFont.text(13, .bold))
                        .foregroundStyle(.white)
                        .frame(width: 25, height: 25)
                        .background(Circle().fill(Color.accentColor))
                        .offset(x: 3, y: 3)
                        .allowsHitTesting(false)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(heading).fixedSize(horizontal: false, vertical: true)
                    .font(BrandFont.text(15, .semibold))
                    .foregroundColor(.white)
                Text(instructions)
                    .font(BrandFont.text(12))
                    .foregroundColor(.white.opacity(0.76))
                    .fixedSize(horizontal: false, vertical: true)
                if kind == .accessibility && PermissionCopy.modern && !granted {
                    Button(PermissionCopy.settings, action: PermissionHelper.openControlSettings)
                }
                if kind == .screenRecording {
                    Button(granted ? L("Restart", "Yeniden başlat") : L("I granted permission. Restart", "İzni verdim, yeniden başlat"), action: restart)
                        .buttonStyle(.plain)
                        .font(BrandFont.text(11, .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor, in: Capsule())
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 18)
        .padding(.trailing, 16)
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 18).fill(Color.black.opacity(0.78)))
        }
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.25)))
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Image(systemName: "xmark").font(BrandFont.text(10, .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L("Close", "Kapat", "关闭"))
            .buttonStyle(.plain)
            .foregroundColor(.white.opacity(0.65))
            .padding(9)
        }
    }
}

private struct DraggableAppIcon: NSViewRepresentable {
    func makeNSView(context: Context) -> AppIconDragView { AppIconDragView() }
    func updateNSView(_ view: AppIconDragView, context: Context) {}
}

private final class AppIconDragView: NSView, NSDraggingSource {
    private let icon: NSImage = {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)
        }
        let reviewIcon = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/AppIcon.icns")
        return NSImage(contentsOf: reviewIcon) ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)
    }()
    private var down: NSPoint?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wantsLayer = true
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0.72
        animation.toValue = 1.0
        animation.duration = 1.2
        animation.autoreverses = true
        animation.repeatCount = .infinity
        layer?.add(animation, forKey: "permissionHintPulse")
    }

    override func draw(_ dirtyRect: NSRect) {
        icon.draw(in: bounds.insetBy(dx: 2, dy: 2))
    }

    override func mouseDown(with event: NSEvent) { down = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        guard let down else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - down.x, point.y - down.y) > 4 else { return }
        self.down = nil
        let pasteboard = NSPasteboardItem()
        pasteboard.setString(Bundle.main.bundleURL.absoluteString, forType: .fileURL)
        let item = NSDraggingItem(pasteboardWriter: pasteboard)
        item.setDraggingFrame(bounds, contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .generic]
    }
}
