import AppKit
import ApplicationServices
import SwiftUI

final class PermissionHelper {
    enum Kind { case accessibility, screenRecording }
    static let shared = PermissionHelper()

    private var panel: NSPanel?
    private var timer: Timer?
    private var kind: Kind = .accessibility
    private var granted = false
    private var closeTask: DispatchWorkItem?

    private init() {}

    func registerAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func request(_ kind: Kind) {
        // Register with TCC before opening the matching pane so the app appears in its list.
        switch kind {
        case .accessibility: registerAccessibility()
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        }
        let pane = kind == .accessibility ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
        show(kind)
    }

    private func show(_ kind: Kind) {
        close()
        self.kind = kind
        granted = false
        let size = NSSize(width: 390, height: 154)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 600)
        let rect = NSRect(x: area.midX - size.width / 2, y: area.minY + 58, width: size.width, height: size.height)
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
        let allowed = kind == .accessibility ? AXIsProcessTrusted() : CGPreflightScreenCaptureAccess()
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
            view.frame = NSRect(x: 0, y: 0, width: 390, height: 154)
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
    let kind: PermissionHelper.Kind
    let granted: Bool
    let close: () -> Void
    let restart: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                DraggableAppIcon()
                    .frame(width: 72, height: 72)
                if !granted {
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
                Text(granted ? L("Permission granted ✓", "İzin verildi ✓") : L("Drag Tunluk into the list", "Tunluk’u listeye sürükle"))
                    .font(BrandFont.text(15, .semibold))
                    .foregroundColor(.white)
                Text(kind == .accessibility ? L("Drop it in the Accessibility list, then turn it on.", "Erişilebilirlik listesine bırak, sonra anahtarı aç.") :
                     L("Drop it in the Screen Recording list, then turn it on.", "Ekran Kaydı listesine bırak, sonra anahtarı aç."))
                    .font(BrandFont.text(12))
                    .foregroundColor(.white.opacity(0.76))
                    .fixedSize(horizontal: false, vertical: true)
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
        .frame(width: 390, height: 154)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 18).fill(Color.black.opacity(0.78)))
        }
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.25)))
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Image(systemName: "xmark").font(BrandFont.text(10, .semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .foregroundColor(.white.opacity(0.65))
            .padding(10)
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
