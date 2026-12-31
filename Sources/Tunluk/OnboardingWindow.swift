import AppKit
import SwiftUI
import CoreGraphics
import CoreText
import AVFoundation
import CoreVideo
import WebKit

final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let shared = OnboardingWindowController()
    private var window: NSWindow?
    private static let doneKey = "onboardingDone"
    /// Last setup step reached (4...7). Granting Screen Recording makes macOS offer "Quit & Reopen";
    /// after that relaunch the setup resumes here instead of replaying the intro or ending.
    static let stepKey = "onboardingStep"
    static let finishedNotification = Notification.Name("tunlukOnboardingFinished")
    var isNeeded: Bool { !UserDefaults.standard.bool(forKey: Self.doneKey) }
    /// Only explicit user actions finish the setup (Finish, Cancel, Esc, close button) — never a quit.
    private func markDone() {
        guard isNeeded else { return }
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        UserDefaults.standard.removeObject(forKey: Self.stepKey)
        NotificationCenter.default.post(name: Self.finishedNotification, object: nil)
    }
    /// Setup is dark by default; the sun/moon button in the header switches it to light.
    static let lightKey = "onboardingLight"
    func applyAppearance() {
        window?.appearance = NSAppearance(named: UserDefaults.standard.bool(forKey: Self.lightKey) ? .aqua : .darkAqua)
    }
    func showIfNeeded() { if isNeeded { show() } }
    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 592),
                             styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Tunluk"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.backgroundColor = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(calibratedWhite: 0.03, alpha: 1) : NSColor(calibratedRed: 0.965, green: 0.965, blue: 0.957, alpha: 1) }
            w.delegate = self
            w.center()
            window = w
        }
        applyAppearance()
        if window?.isVisible != true {
            let saved = UserDefaults.standard.integer(forKey: Self.stepKey)
            let resume = isNeeded && (4...7).contains(saved) ? saved : 0
            let host = NSHostingController(rootView: OnboardingView(initialStep: resume))
            host.sizingOptions = []          // keep the 760x592 frame; the view itself covers the titlebar
            window?.contentViewController = host
            window?.setContentSize(NSSize(width: 760, height: 592))
        }
        if let window, !window.isVisible { centerExactly(window) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    func close() { markDone(); window?.close() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { markDone(); return true }
    /// NSWindow.center() sits a bit above the middle; put it in the true centre of the screen under the mouse.
    private func centerExactly(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame, size = window.frame.size
        window.setFrameOrigin(NSPoint(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded()))
    }
    /// Pause the animations while the window is covered, hidden or minimised.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        OnboardingVisibility.shared.visible = window.occlusionState.contains(.visible)
    }
    func windowWillClose(_ notification: Notification) {
        PermissionHelper.shared.dismissOnboardingGuide()
        window?.contentViewController = nil
    }
#if tunluk_dev
    @MainActor static func renderDebug(to directory: String) {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let names = ["splash", "edge", "layouts", "switcher", "accessibility", "recording", "preferences", "done", "welcome"]
            let frames: [(Int, Double?, String)] = (0..<9).map { step in
                (step, nil, String(format: "onboarding-%02d-%@.png", step + 1, names[step]))
            } + [0.4, 4.5].map { (0, $0, String(format: "onboarding-splash-t%.1f.png", $0)) }
              + (1...3).flatMap { scene in
                [0.5, 1.2, 1.6, 2.0, 2.3, 3.0, 4.4, 4.8, 5.2].map { t in
                    (scene, t, String(format: "onboarding-scene-%@-t%.1f.png", ["A", "B", "C"][scene - 1], t))
                }
            }
            for (step, time, name) in frames {
                let host = NSHostingView(rootView: OnboardingView(initialStep: step, debug: true, renderTime: time))
                host.frame = NSRect(x: 0, y: 0, width: 760, height: 592)
                let offscreen = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                                         backing: .buffered, defer: false)
                if let a = devRenderAppearance() { offscreen.appearance = a }
                offscreen.contentView = host
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds),
                      rep.pixelsWide > 0, rep.pixelsHigh > 0 else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                guard let png = rep.representation(using: .png, properties: [:]) else { continue }
                let url = folder.appendingPathComponent(name)
                try png.write(to: url, options: .atomic)
                print("onboarding render written: \(url.path)")
                offscreen.contentView = nil
            }
        } catch { print("onboarding render failed: \(error.localizedDescription)") }
    }
#endif
#if tunluk_dev
    @MainActor static func renderVideo(to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        let width = 1520, height = 1184, fps: Int32 = 30
        func makeWriter() throws -> (AVAssetWriter, AVAssetWriterInput) {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            return (writer, input)
        }
        let (writer, input) = try makeWriter()
        var ffmpeg: Process?
        var pipe: Pipe?
        let directWriter = writer.startWriting()
        if !directWriter {
            let failure = writer.error ?? NSError(domain: "OnboardingVideo", code: 1)
            let candidates: [String?] = [ProcessInfo.processInfo.environment["tunluk_ffmpeg"],
                              "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
            guard let executable = candidates.compactMap({ $0 }).first(where: FileManager.default.isExecutableFile(atPath:))
                else { throw failure }
            try? FileManager.default.removeItem(at: url)
            let process = Process()
            let stdin = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.standardInput = stdin
            process.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-f", "rawvideo",
                                 "-pixel_format", "rgba", "-video_size", "1520x1184", "-framerate", "30",
                                 "-i", "pipe:0", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "18", url.path]
            try process.run()
            ffmpeg = process
            pipe = stdin
            print("onboarding video: using software H.264 encoder")
        }
        let adaptor = directWriter ? AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                                          kCVPixelBufferWidthKey as String: width,
                                          kCVPixelBufferHeightKey as String: height,
                                          kCVPixelBufferCGImageCompatibilityKey as String: true]) : nil
        if directWriter { writer.startSession(atSourceTime: .zero) }
        // Each tuple is step, duration. A 0.55-second camera move bridges each step.
        let stages: [(Int, Double)] = [(0, 5), (1, 7.8), (2, 7.8), (3, 7.8),
                                       (4, 1.5), (5, 1.5), (6, 1.5), (7, 3)]
        var frame = 0
        for (index, stage) in stages.enumerated() {
            let count = Int(stage.1 * Double(fps))
            for n in 0..<count {
                if n % 30 == 0 { print("onboarding video frame \(frame)") }
                let t = Double(n) / Double(fps)
                let transition = index > 0 ? Motion.smooth(t, 0, 0.55) : 1
                let view = ZStack {
                    if index > 0 && transition < 1 {
                        OnboardingView(initialStep: stages[index - 1].0, debug: true,
                                       renderTime: stages[index - 1].1 - 0.03, simulatedGranted: true)
                            .scaleEffect(1 - 0.07 * transition)
                            .offset(x: -55 * transition).opacity(1 - transition)
                    }
                    OnboardingView(initialStep: stage.0, debug: true, renderTime: t,
                                   simulatedGranted: stage.0 == 4 || stage.0 == 5 ? t > 0.8 : true)
                        .scaleEffect(0.96 + 0.04 * transition)
                        .offset(x: 90 * (1 - transition)).opacity(transition)
                }.frame(width: 760, height: 592)
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(x: 0, y: 0, width: 760, height: 592)
                let offscreen = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                offscreen.appearance = NSAppearance(named: .darkAqua)   // the promo video stays dark
                offscreen.contentView = host
                host.layoutSubtreeIfNeeded()
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32) else { continue }
                rep.size = NSSize(width: 760, height: 592)
                host.cacheDisplay(in: host.bounds, to: rep)
                if let pipe, let bytes = rep.bitmapData {
                    pipe.fileHandleForWriting.write(Data(bytes: bytes, count: width * height * 4))
                    frame += 1
                    offscreen.contentView = nil
                    continue
                }
                guard let cgImage = rep.cgImage, let adaptor,
                      let pool = adaptor.pixelBufferPool else { continue }
                var optionalBuffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &optionalBuffer) == kCVReturnSuccess,
                      let buffer = optionalBuffer else { continue }
                CVPixelBufferLockBaseAddress(buffer, [])
                if let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                           bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) {
                    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                let readyUntil = Date().addingTimeInterval(10)
                while !input.isReadyForMoreMediaData && Date() < readyUntil { Thread.sleep(forTimeInterval: 0.005) }
                guard input.isReadyForMoreMediaData else { throw writer.error ?? NSError(domain: "OnboardingVideo", code: 5) }
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: fps)) else {
                    throw writer.error ?? NSError(domain: "OnboardingVideo", code: 2)
                }
                frame += 1
                offscreen.contentView = nil
            }
            print("onboarding video stage \(index + 1)/\(stages.count)")
        }
        if let ffmpeg, let pipe {
            try? pipe.fileHandleForWriting.close()
            ffmpeg.waitUntilExit()
            guard ffmpeg.terminationStatus == 0 else { throw NSError(domain: "OnboardingVideo", code: 4) }
        } else {
            input.markAsFinished()
            let done = DispatchSemaphore(value: 0)
            writer.finishWriting { done.signal() }
            done.wait()
            guard writer.status == .completed else { throw writer.error ?? NSError(domain: "OnboardingVideo", code: 3) }
        }
        print("onboarding video written: \(url.path) (\(frame) frames)")
    }
#endif
}

/// Whether the onboarding window can currently be seen (drives TimelineView pausing).
final class OnboardingVisibility: ObservableObject {
    static let shared = OnboardingVisibility()
    @Published var visible = true
}

@MainActor private final class OnboardingState: ObservableObject {
    @Published var splashDone = false
    @Published var introFinished = false
    @Published var setupSettled = false
    @Published var step: Int { didSet { animationStart = Date() } }
    @Published var direction = 1
    var animationStart = Date()
    @Published var splashPhase = 0
    @Published var doneAppeared = false
    @Published var trusted = Permissions.isTrusted
    @Published var limited = Permissions.isLimited
    @Published var snapping = Settings.shared.enabled
    @Published var recording = false
    var trustedGrantTime: Date?
    var recordingGrantTime: Date?
    @Published var login = LoginItem.isEnabled
    @Published var switcher = Settings.shared.switcherEnabled {
        didSet { Settings.shared.switcherEnabled = switcher }
    }
    @Published var middleScroll = Settings.shared.middleScrollEnabled {
        didSet { Settings.shared.middleScrollEnabled = middleScroll }
    }
    @Published var loginError: String?
    @Published var welcome = false
    var welcomeStart = Date()
    init(step: Int, welcome: Bool = false) {
        self.step = step; self.welcome = welcome
        // Middle-button scrolling starts off in setup; the user turns it on here if they want it.
        if UserDefaults.standard.object(forKey: "middleScrollEnabled") == nil {
            Settings.shared.middleScrollEnabled = false
            middleScroll = false
        }
    }
    func refresh() {
        if step == 7 && snapping != Settings.shared.enabled { snapping = Settings.shared.enabled }
        let newTrusted = Permissions.isTrusted
        let newLimited = Permissions.isLimited
        if limited != newLimited { limited = newLimited }
        let newRecording = step == 5 && CGPreflightScreenCaptureAccess()
        if newTrusted && !trusted { trustedGrantTime = Date() }
        if newRecording && !recording { recordingGrantTime = Date() }
        if trusted != newTrusted { trusted = newTrusted }
        if recording != newRecording { recording = newRecording }
    }
    func setLogin(_ value: Bool) {
        do { try LoginItem.set(value); loginError = nil }
        catch { loginError = error.localizedDescription }
        login = LoginItem.isEnabled
    }
}

private struct OnboardingView: View {
    @AppStorage("appLanguage") private var language = AppLanguage.en.rawValue
    @AppStorage(OnboardingWindowController.lightKey) private var light = false
    @StateObject private var state: OnboardingState
    @ObservedObject private var visibility = OnboardingVisibility.shared
    private let debug: Bool
    private let renderTime: Double?
    private let simulatedGranted: Bool
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private let blue = Color(red: 0.28, green: 0.56, blue: 0.98)
    init(initialStep: Int = 0, debug: Bool = false, renderTime: Double? = nil, simulatedGranted: Bool = false) {
        let step = initialStep == 5 && !Self.setupSteps.contains(5) ? 6 : min(initialStep, 7)
        _state = StateObject(wrappedValue: OnboardingState(step: step, welcome: initialStep == 8))
        self.debug = debug
        self.renderTime = renderTime
        self.simulatedGranted = simulatedGranted
    }
    private static let logo: NSImage? = {
        let bundled = Bundle.main.url(forResource: "Logo", withExtension: "png")
        let source = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/icon/tunluk-icon.png")
        return (bundled ?? (FileManager.default.fileExists(atPath: source.path) ? source : nil))
            .flatMap(NSImage.init(contentsOf:))
    }()
    var body: some View {
        ZStack {
            if state.step == 0 { (debug || IntroWebView.url == nil ? AnyView(splash) : AnyView(introSplash)).transition(stepTransition) }
            else { content.id(state.step).transition(stepTransition) }
            if state.welcome { welcomeScreen.transition(.opacity).zIndex(5) }
        }
        .id(language)
        .font(BrandFont.text(13))
        .frame(width: 760, height: 592)
        .onChange(of: state.step) { step in
            if !debug { PermissionHelper.shared.dismissOnboardingGuide() }
            if !debug && step >= 4 { UserDefaults.standard.set(step, forKey: OnboardingWindowController.stepKey) }
        }
        .ignoresSafeArea()
        .background(Button("") { cancel() }.keyboardShortcut(.cancelAction).opacity(0).allowsHitTesting(false))
        .animation(reduceMotion || debug ? nil : .spring(response: 0.58, dampingFraction: 0.83), value: state.step)
        .animation(reduceMotion || debug ? nil : .easeInOut(duration: 0.55), value: state.welcome)
        .task(id: state.welcome) {
            guard state.welcome, !debug else { return }
            try? await Task.sleep(nanoseconds: reduceMotion ? 1_200_000_000 : 2_400_000_000)
            if !Task.isCancelled { OnboardingWindowController.shared.close() }
        }
        .onAppear {
            state.refresh()
            if debug || reduceMotion { state.splashPhase = 3 }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.refresh() }
        .task(id: state.step) {
            if state.step == 7 {
                if debug || reduceMotion { state.doneAppeared = true }
                else { withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) { state.doneAppeared = true } }
            } else { state.doneAppeared = false }
            guard !debug, state.step == 4 || state.step == 5 || state.step == 7 else { return }
            while !Task.isCancelled {
                state.refresh()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
    private var stepTransition: AnyTransition {
        .asymmetric(insertion: .offset(x: CGFloat(state.direction) * 90).combined(with: .scale(scale: 0.96)).combined(with: .opacity),
                    removal: .offset(x: CGFloat(-state.direction) * 50).combined(with: .scale(scale: 0.93)).combined(with: .opacity))
    }
    /// WebGL intro (Resources/intro/intro.html) with a skip button; L("Start", "Başla") appears when it ends.
    private var introSplash: some View {
        ZStack {
            Color(red: 0.03, green: 0.03, blue: 0.03)
            IntroWebView { withAnimation(.easeOut(duration: 0.6)) { state.introFinished = true } }
            VStack {
                HStack {
                    Spacer()
                    Button(L("Skip", "Geç")) { next() }
                        .buttonStyle(.plain).font(BrandFont.text(12, .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.white.opacity(0.08), in: Capsule())
                        .opacity(state.introFinished ? 0 : 1)
                }
                Spacer()
                VStack(spacing: 10) {
                    Button(L("Start", "Başla")) { next() }.buttonStyle(OnboardingPrimaryButton(color: blue))
                        .controlSize(.large).frame(width: 160).keyboardShortcut(.defaultAction)
                    Button(closeTitle) { cancel() }.buttonStyle(.plain)
                        .font(BrandFont.text(12)).foregroundStyle(.white.opacity(0.5))
                }
                .opacity(state.introFinished ? 1 : 0).allowsHitTesting(state.introFinished)
                .padding(.bottom, 48)
            }
            .padding(.top, 44).padding(.trailing, 48)
        }
        .environment(\.colorScheme, .dark)   // the intro is always the dark drawing
        .task {
            // Fallback in case the page never reports the end (e.g. WebGL unavailable).
            try? await Task.sleep(nanoseconds: 22_000_000_000)
            if !state.introFinished { withAnimation { state.introFinished = true } }
        }
    }
    private var splash: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0,
                                paused: debug || reduceMotion || state.splashDone || !visibility.visible)) { context in
            let t = renderTime ?? (reduceMotion || debug || state.splashDone ? 4.5 :
                min(4.5, context.date.timeIntervalSince(state.animationStart)))
            let logoIn = Motion.smooth(t, 2.45, 0.8)
            let helloAway = Motion.smooth(t, 2.22, 0.7)
            ZStack {
                Color(red: 0.025, green: 0.035, blue: 0.07)
                Aurora(time: t, blue: blue)
                VStack(spacing: 0) {
                    Spacer()
                    ZStack {
                        Circle().fill(RadialGradient(colors: [blue.opacity(0.25 * logoIn), .clear], center: .center, startRadius: 5, endRadius: 105))
                            .frame(width: 210, height: 210).scaleEffect(0.9 + 0.08 * sin(t * 3))
                        logoView(96).scaleEffect(0.80 + 0.20 * logoIn)
                            .blur(radius: 9 * (1 - logoIn)).opacity(logoIn)
                        HandwrittenHello(progress: Motion.smooth(t, 0.1, 2.18), fill: Motion.smooth(t, 1.90, 0.45))
                            .frame(width: 360, height: 112)
                            .scaleEffect(1 - 0.35 * helloAway)
                            .offset(y: -60 * helloAway)
                            .opacity(1 - Motion.smooth(t, 2.43, 0.35))
                    }.frame(height: 112)
                    HStack(spacing: 0) {
                        ForEach(Array("Tunluk".enumerated()), id: \.offset) { index, letter in
                            let reveal = Motion.smooth(t, 3.05 + Double(index) * 0.055, 0.42)
                            Text(String(letter)).opacity(reveal)
                                .blur(radius: 5 * (1 - reveal)).offset(y: 9 * (1 - reveal))
                        }
                    }
                    .font(BrandFont.wordmark(49))
                    .foregroundStyle(.white).padding(.top, 28)
                    Text(L("Your windows, right where you want them.", "Pencerelerin, tam istediğin yerde."))
                        .font(BrandFont.text(16, .regular)).foregroundStyle(.white.opacity(0.64))
                        .padding(.top, 13).opacity(Motion.smooth(t, 3.62, 0.45))
                    Spacer()
                    Button(L("Start", "Başla")) { next() }.buttonStyle(OnboardingPrimaryButton(color: blue))
                        .controlSize(.large).frame(width: 160).keyboardShortcut(.defaultAction)
                        .opacity(Motion.smooth(t, 4.05, 0.35)).padding(.bottom, 48)
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .task {
            // The intro settles after ~4.5 s; stop redrawing it after that.
            guard !debug, !reduceMotion, renderTime == nil else { return }
            try? await Task.sleep(nanoseconds: 4_600_000_000)
            while !visibility.visible && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            state.splashDone = true
        }
    }
    private var content: some View {
        ZStack {
            BlueprintBackground()
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    LogoLineArt().stroke(Silver.base, lineWidth: 1).frame(width: 22, height: 22).accessibilityHidden(true)
                    Text("Tunluk").font(BrandFont.wordmark(13)).foregroundStyle(Silver.white)
                    Spacer()
                    Picker("", selection: Binding(get: { language }, set: { AppLanguage.select($0) })) {
                        Text("English").tag("en")
                        Text("Türkçe").tag("tr")
                        Text("简体中文").tag(AppLanguage.zhHans.rawValue)
                    }
                    .labelsHidden().frame(width: 114)
                    .accessibilityLabel(Text(L("Language", "Dil", "语言")))
                    Button {
                        light.toggle()
                        OnboardingWindowController.shared.applyAppearance()
                    } label: {
                        Image(systemName: light ? "moon" : "sun.max")
                            .font(.system(size: 12, weight: .regular)).foregroundStyle(Silver.mid)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(light ? L("Dark appearance", "Koyu görünüm") : L("Light appearance", "Açık görünüm"))
                    .accessibilityLabel(light ? L("Dark appearance", "Koyu görünüm") : L("Light appearance", "Açık görünüm"))
                    .padding(.trailing, 14)
                    Text(L("SETUP", "KURULUM")).font(BrandFont.text(10, .medium)).tracking(3.2).foregroundStyle(Silver.mid)
                        .padding(.trailing, -3)
                }
                .padding(.bottom, 34)
                if state.step <= 3 { tour } else { setup }
                Spacer(minLength: 0)
                footer
            }
            .padding(.horizontal, 48).padding(.top, 62).padding(.bottom, 48)
        }
        .id(light)   // redraw the canvas background with the new appearance
    }
    /// Kept out of `welcomeScreen`: Xcode 26 cannot type-check the joined text inside that view in time.
    private var welcomeTitle: Text {
        let before: Text = Text(L("Welcome to ", "", "欢迎使用 ")).font(BrandFont.text(28, .medium))
        let name: Text = Text("Tunluk").font(BrandFont.wordmark(28))
        let after: Text = Text(L("", "’a hoş geldin", "")).font(BrandFont.text(28, .medium))
        return before + name + after
    }
    private var welcomeScreen: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: debug || reduceMotion || !visibility.visible)) { context in
            let t = debug || reduceMotion ? 1.9 : context.date.timeIntervalSince(state.welcomeStart)
            let logoIn = Motion.smooth(t, 0.0, 0.8)
            let textIn = Motion.smooth(t, 0.7, 0.7)
            let lineIn = Motion.smooth(t, 1.1, 0.8)
            let out = debug || reduceMotion ? 0 : Motion.smooth(t, 2.0, 0.4)
            ZStack {
                BlueprintBackground(strong: true)
                VStack(spacing: 0) {
                    logoView(108).scaleEffect(0.84 + 0.16 * logoIn)
                        .blur(radius: 8 * (1 - logoIn)).opacity(logoIn)
                    welcomeTitle
                        .foregroundStyle(Silver.title)
                        .padding(.leading, 6).padding(.top, 34)
                        .blur(radius: 5 * (1 - textIn)).offset(y: 6 * (1 - textIn)).opacity(textIn)
                    Rectangle()
                        .fill(LinearGradient(colors: [.clear, Silver.base, .clear], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 340 * lineIn, height: 1).opacity(0.9).padding(.top, 20)
                }
                .offset(y: 4)
                .opacity(1 - out)
            }
            .overlay(Silver.bg.opacity(out).allowsHitTesting(false))
            .contentShape(Rectangle())
            .onTapGesture { if !debug { OnboardingWindowController.shared.close() } }
        }
    }
    private var tour: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                paused: debug || reduceMotion || !visibility.visible)) { context in
            let t = renderTime ?? (debug || reduceMotion ? 6.5 :
                context.date.timeIntervalSince(state.animationStart).truncatingRemainder(dividingBy: 7.8))
            let titleIn = Motion.smooth(t, 0.12, 0.44)
            let subtitleIn = Motion.smooth(t, 0.25, 0.45)
            VStack(spacing: 0) {
                MiniDesktop(scene: state.step, time: t, blue: blue)
                    .frame(height: 265)
                Text(["", L("Drag to an edge to snap", "Kenara sürükle, yerine otursun"), L("Choose your layout", "Düzenini seç"),
                      L("Switch windows with ⌘ Tab by default", "Varsayılan geçiş kısayolu ⌘ Tab")][clamped: state.step])
                    .font(BrandFont.text(27, .semibold)).tracking(-0.5).padding(.top, 18)
                    .blur(radius: 6 * (1 - titleIn)).offset(y: 8 * (1 - titleIn)).opacity(titleIn)
                Text(["", L("Drag a window to the edge of the screen and Tunluk snaps it into place.", "Pencereyi ekranın kenarına taşı; Tunluk onu yerine yerleştirir."),
                      L("Choose a layout from the bar at the top of the screen.", "Üst kenardaki çubuktan çalışma alanına uygun düzeni seç."),
                      L("Preview open windows and switch to the one you want.", "Açık pencerelerini önizleyerek hızla istediğine geç.")][clamped: state.step])
                    .font(BrandFont.text(14)).foregroundStyle(.secondary).padding(.top, 9)
                    .blur(radius: 6 * (1 - subtitleIn)).offset(y: 8 * (1 - subtitleIn)).opacity(subtitleIn)
            }
            .frame(maxWidth: .infinity)
        }
    }
    private var setup: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                paused: debug || reduceMotion || state.setupSettled || !visibility.visible)) { context in
            setupBody(time: renderTime ?? (debug || reduceMotion ? 1.4 :
                context.date.timeIntervalSince(state.animationStart)))
        }
        // Animate the entrance (and a fresh permission grant), then stop redrawing.
        .task(id: "\(state.step)-\(state.trusted)-\(state.recording)") {
            state.setupSettled = false
            guard !debug, !reduceMotion, renderTime == nil else { return }
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled { state.setupSettled = true }
        }
    }
    private func setupBody(time: Double) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8)
            ZStack {
                RoundedRectangle(cornerRadius: 20).fill(Silver.card)
                RoundedRectangle(cornerRadius: 20).stroke(Silver.ink(dark: 0.55, light: 0.45), lineWidth: 1)
                RoundedRectangle(cornerRadius: 27).stroke(Silver.base.opacity(0.14 + 0.05 * sin(time * 2.2)), lineWidth: 1)
                    .padding(-8)
                if state.step == 7 && (needsAccess || Permissions.scopeUnavailable || !state.snapping) {
                    Image(systemName: "info.circle").font(BrandFont.text(32)).foregroundStyle(Silver.base)
                } else if state.step == 7 {
                    Color.clear.frame(width: 64, height: 64).overlay(
                        Circle().stroke(Silver.base.opacity(0.4 * (1 - Motion.smooth(time, 0.7, 0.85))), lineWidth: 1)
                            .frame(width: 40 + 80 * Motion.smooth(time, 0.45, 0.9),
                                   height: 40 + 80 * Motion.smooth(time, 0.45, 0.9)))
                    CheckStroke().trim(from: 0, to: Motion.smooth(time, 0.1, 0.65))
                        .stroke(Silver.white, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                        .frame(width: 30, height: 30)
                } else {
                    Image(systemName: ["", "", "", "", "hand.raised", "rectangle.on.rectangle",
                                       "slider.horizontal.3"][clamped: state.step])
                        .font(BrandFont.text(32, .ultraLight)).foregroundStyle(Silver.base)
                }
            }.frame(width: 64, height: 64).padding(.bottom, 16).accessibilityHidden(true)
            Text(["", "", "", "", PermissionCopy.modern ? PermissionCopy.controlTitle : L("Accessibility permission", "Erişilebilirlik izni"),
                  L("Window previews", "Pencere önizlemeleri", "窗口预览"),
                  L("Choose your preferences", "Tercihlerini belirle"), L("Setup summary", "Kurulum özeti", "设置概要")][clamped: state.step])
                .font(BrandFont.text(28, .medium)).tracking(-0.4).foregroundStyle(Silver.white)
                .blur(radius: 6 * (1 - Motion.smooth(time, 0.12, 0.45)))
                .offset(y: 8 * (1 - Motion.smooth(time, 0.12, 0.45)))
            Text(["", "", "", "", PermissionCopy.modern ? L(
                      "Choose which apps Tunluk can move and resize windows in. You can also set this up later.",
                      "Pencerelerini taşımak ve boyutlandırmak istediğin uygulamaları seç. Bunu daha sonra da yapabilirsin.",
                      "选择允许 Tunluk 移动窗口和调整窗口大小的应用。你也可以稍后设置。") : L("Tunluk needs this permission to move and snap windows.", "Pencereleri sürükleyip yerleştirmek için bu izin gerekir."),
                  L("Screen access is optional. Skip to use app icons instead of previews. Tunluk doesn’t capture audio.",
                    "Ekran izni isteğe bağlı. Atlarsan önizlemeler yerine uygulama simgeleri görünür. Tunluk ses kaydetmez.",
                    "屏幕权限可选。跳过后将显示应用图标。Tunluk 不录音。"),
                  L("Changes are saved immediately, even if you close setup.", "Kurulumu kapatsan da değişikliklerin anında kaydedilir.", "更改会立即保存，即使关闭设置也会保留。"),
                  summaryText][clamped: state.step])
                .font(BrandFont.text(14)).foregroundStyle(Silver.mid)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 510).padding(.top, 9)
                .blur(radius: 6 * (1 - Motion.smooth(time, 0.26, 0.45)))
                .offset(y: 8 * (1 - Motion.smooth(time, 0.26, 0.45)))
            setupCard(time: time).padding(.top, 20)
            Spacer(minLength: 8)
        }.frame(maxWidth: .infinity)
    }
    @ViewBuilder private func setupCard(time: Double) -> some View {
        if state.step == 4 {
            permissionCard(state.trusted || state.limited || simulatedGranted, PermissionCopy.controlTitle,
                           grantAge: renderTime == nil ? state.trustedGrantTime.map { Date().timeIntervalSince($0) } : time - 0.8) {
                PermissionHelper.shared.request(.accessibility, fromOnboarding: true)
                state.refresh()
            }
        } else if state.step == 5 {
            permissionCard(state.recording || simulatedGranted, PermissionCopy.screenTitle,
                           grantAge: renderTime == nil ? state.recordingGrantTime.map { Date().timeIntervalSince($0) } : time - 0.8) {
                PermissionHelper.shared.request(.screenRecording, fromOnboarding: true)
                state.refresh()
            }
        } else if state.step == 6 {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(L("Launch at login", "Girişte başlat"), isOn: Binding(get: { state.login }, set: { state.setLogin($0) }))
                    .toggleStyle(OnboardingTrailingSwitchStyle())
                Rectangle().fill(Silver.base.opacity(0.18)).frame(height: 1)
                Toggle(L("Use the window switcher", "Pencere değiştiriciyi kullan"), isOn: $state.switcher)
                    .toggleStyle(OnboardingTrailingSwitchStyle())
                Rectangle().fill(Silver.base.opacity(0.18)).frame(height: 1)
                VStack(alignment: .leading, spacing: 7) {
                    Toggle(L("Middle-button scrolling", "Orta tuşla kaydırma"), isOn: $state.middleScroll)
                        .toggleStyle(OnboardingTrailingSwitchStyle())
                    Text(L("Hold the middle mouse button and move to scroll. Works in browsers, documents and most apps. Turned off automatically in games, design and 3D apps. You can turn it off for any app later in Settings → Middle-button scrolling.",
                           "Orta tuşa basılı tutup fareyi oynatarak kaydır. Tarayıcılarda, belgelerde ve çoğu uygulamada çalışır. Oyunlarda, tasarım ve 3B programlarında kendiliğinden kapalıdır. İstemediğin uygulamada daha sonra Ayarlar → Orta tuşla kaydırma’dan kapatabilirsin."))
                        .font(BrandFont.text(11)).foregroundStyle(Silver.mid)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = state.loginError { Text(error).font(BrandFont.text(10)).foregroundStyle(Silver.mid) }
            }
            .tint(Silver.base).foregroundStyle(Silver.white.opacity(0.92))
            .frame(width: 480).padding(16).modifier(SilverCard())
        } else {
            HStack(spacing: 12) {
                LogoLineArt().stroke(Silver.base, lineWidth: 1.1).frame(width: 30, height: 30).accessibilityHidden(true)
                Text(L("Click this menu bar icon for settings", "Ayarlar için menü çubuğunda bu simgeye tıkla")).font(BrandFont.text(13, .medium)).foregroundStyle(Silver.white)
            }
            .padding(17).modifier(SilverCard())
            if needsAccess || state.limited || Permissions.scopeUnavailable {
                Button(accessTitle) {
                    PermissionHelper.shared.request(.accessibility, fromOnboarding: true)
                    state.refresh()
                }.buttonStyle(OnboardingOutlineButton()).padding(.top, 12)
            }
        }
    }
    private func permissionCard(_ allowed: Bool, _ title: String, grantAge: Double?,
                                action: @escaping () -> Void) -> some View {
        let manage = state.step == 4 && PermissionCopy.modern
        let limited = state.step == 4 && state.limited
        let granted = allowed ? Motion.smooth(grantAge ?? 1, 0, 0.5) : 0
        let actionTitle = allowed ? L("Manage", "Yönet", "管理")
            : manage ? L("Choose Apps…", "Uygulama Seç…", "选择应用…")
            : state.step == 5 ? L("Allow Previews…", "Önizlemeye İzin Ver…", "允许预览…")
            : L("Grant permission", "İzin ver", "授予权限")
        return HStack(spacing: 15) {
            ZStack {
                Circle().stroke(Silver.base.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .frame(width: 17, height: 17).opacity(allowed ? 0 : 1)
                if allowed {
                    CheckStroke().trim(from: 0, to: granted)
                        .stroke(Silver.white, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .frame(width: 16, height: 16)
                }
            }.frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.semibold).foregroundStyle(Silver.white)
                Text(state.step == 4 && allowed && Permissions.scopeUnavailable ? PermissionCopy.scopeWarning : limited ? PermissionCopy.limited : allowed ? L("Permission granted", "İzin verildi") : L("Not enabled", "Etkin değil", "未启用"))
                    .font(BrandFont.text(10)).foregroundStyle(Silver.base)
            }
            Spacer()
            if !allowed || manage || limited || (state.step == 4 && Permissions.scopeUnavailable) {
                Button(actionTitle, action: action)
                    .fixedSize()
                    .buttonStyle(OnboardingOutlineButton())
            }
        }
        .frame(width: 480).padding(20).modifier(SilverCard())
    }
    private var closeTitle: String {
        L("Close setup", "Kurulumu kapat", "关闭设置")
    }
    private var needsAccess: Bool { !state.trusted && !state.limited && !simulatedGranted }
    private var accessTitle: String {
        if needsAccess { return L("Grant permission", "İzin ver", "授予权限") }
        return Permissions.scopeUnavailable ? PermissionCopy.settings : L("Manage", "Yönet", "管理")
    }
    private var summaryText: String {
        let access: String
        if needsAccess {
            access = L("Snapping requires Accessibility permission.", "Pencere yerleştirme için Erişilebilirlik izni gerekiyor.", "窗口贴靠需要辅助功能权限。")
        } else if Permissions.scopeUnavailable {
            access = L("We couldn’t verify which apps Tunluk can control.", "Hangi uygulamalara izin verildiğini doğrulayamadık.", "无法确认 Tunluk 可以控制哪些应用。")
        } else if state.limited {
            access = PermissionCopy.limited
        } else {
            access = ""
        }
        if !state.snapping {
            let path = L("Turn on Drag to snap in Settings → Snapping.", "Ayarlar → Yerleştirme’den Sürükleyerek yerleştirme’yi aç.", "请在“设置 → 窗口贴靠”中打开“拖移贴靠”。")
            return access.isEmpty ? path : access + "\n" + path
        }
        if needsAccess || Permissions.scopeUnavailable { return access }
        if state.limited {
            return L("After setup closes, drag a window from an allowed app to the screen edge.", "Kurulum kapandıktan sonra izin verdiğin bir uygulamanın penceresini ekran kenarına sürükle.", "设置关闭后，将已授权应用的窗口拖到屏幕边缘。")
        }
        return L("After setup closes, drag a window to the screen edge.", "Kurulum kapandıktan sonra bir pencereyi ekran kenarına sürükle.", "设置关闭后，将窗口拖到屏幕边缘。")
    }
    private var nextTitle: String {
        if state.step == 7 && needsAccess {
            return L("Finish without permission", "İzin vermeden bitir", "不授权并完成")
        }
        if state.step == 7 { return L("Finish", "Bitir", "完成") }
        if !simulatedGranted && ((state.step == 4 && !state.trusted && !state.limited)
                                || (state.step == 5 && !state.recording)) {
            return L("Skip for now", "Şimdilik atla", "暂时跳过")
        }
        return L("Next", "İleri", "下一步")
    }
    private var footer: some View {
        VStack(spacing: 21) {
            HStack(spacing: 5) {
                ForEach(Self.setupSteps, id: \.self) { i in
                    Capsule().fill(Silver.line).frame(height: 2)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Silver.white).scaleEffect(x: i <= state.step ? 1 : 0, anchor: .leading)
                        }
                }
            }
            HStack(spacing: 14) {
                HStack(spacing: 7) {
                    ForEach(Self.setupSteps, id: \.self) { i in
                        Circle().fill(i == state.step ? Silver.white : Silver.line)
                            .frame(width: i == state.step ? 7 : 5, height: i == state.step ? 7 : 5)
                    }
                }
                Spacer()
                if state.step < 7 {
                    Button(closeTitle) { cancel() }.buttonStyle(OnboardingTextButton())
                }
                Button(L("Back", "Geri")) { state.direction = -1; withAnimation(reduceMotion ? nil : .spring(response: 0.58, dampingFraction: 0.83)) { state.step = Self.setupSteps.last(where: { $0 < state.step }) ?? 4 } }
                    .buttonStyle(OnboardingTextButton())
                    .opacity(state.step > 4 ? 1 : 0).disabled(state.step <= 4).accessibilityHidden(state.step <= 4)
                Button(nextTitle) { next() }
                    .buttonStyle(OnboardingPrimaryButton(color: Silver.white, minWidth: 104)).keyboardShortcut(.defaultAction)
            }
        }
    }
    /// Setup pages: Accessibility, Screen Recording (switcher thumbnails, optional), preferences, done.
    /// After "Quit & Reopen" the setup resumes on the Screen Recording page (see `stepKey`).
    private static var setupSteps: [Int] {
        if #available(macOS 14, *) { return [4, 5, 6, 7] }
        return [4, 6, 7]
    }
    /// Leave setup; it can be reopened from the menu bar (L("Welcome Screen…", "Hoş geldin ekranı…")).
    private func cancel() { if !debug { OnboardingWindowController.shared.close() } }
    private func next() {
        if state.step == 7 {
            guard !state.welcome else { return }
            if !debug { PermissionHelper.shared.dismissOnboardingGuide() }
            state.welcomeStart = Date()
            state.welcome = true
        } else {
            state.direction = 1
            withAnimation(reduceMotion ? nil : .spring(response: 0.58, dampingFraction: 0.83)) {
                state.step = Self.setupSteps.first(where: { $0 > state.step }) ?? 7
            }
        }
    }
    @ViewBuilder private func logoView(_ size: CGFloat) -> some View {
        logoImage(size).accessibilityHidden(true)
    }
    @ViewBuilder private func logoImage(_ size: CGFloat) -> some View {
        if let logo = Self.logo {
            Image(nsImage: logo).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "rectangle.split.3x1.fill")
                .font(BrandFont.text(size * 0.7)).foregroundStyle(blue).frame(width: size, height: size)
        }
    }
}

private struct OnboardingPrimaryButton: ButtonStyle {
    let color: Color
    var minWidth: CGFloat = 0
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BrandFont.text(13, .semibold))
            .foregroundStyle(Silver.onButton)
            .padding(.horizontal, 24).frame(minWidth: minWidth, minHeight: 32, maxHeight: 32)
            .background(color.opacity(configuration.isPressed ? 0.7 : 0.96), in: Capsule())
    }
}

private enum Silver {
    /// Dark: silver on black. Light: the same drawing in graphite on warm paper.
    static func dyn(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
    static func g(_ w: CGFloat) -> NSColor { NSColor(white: w, alpha: 1) }
    static let base = dyn(g(0.24), g(0.773))                   // #C5C5C5 / #3D3D3D
    static let mid = dyn(g(0.40), g(0.62))
    static let white = dyn(g(0.07), .white)
    static let line = dyn(g(0.83), g(0.188))                   // #303030 / #D4D4D4
    static let title = dyn(g(0.07), g(0.95))
    static let bg = dyn(NSColor(calibratedRed: 0.965, green: 0.965, blue: 0.957, alpha: 1), g(0.031))   // #F6F6F4 / #080808
    static let card = dyn(.white, g(0.075))
    static let onButton = dyn(.white, g(0.03))
    static let glowA = dyn(NSColor(white: 1, alpha: 0.95), NSColor(white: 0.098, alpha: 0.95))
    static let glowB = dyn(NSColor(white: 1, alpha: 0.5), NSColor(white: 0.043, alpha: 0.6))
    static let glowEnd = dyn(NSColor(white: 1, alpha: 0), .clear)
    static let cardShadow = dyn(NSColor(white: 0, alpha: 0.07), .clear)
    /// Graphite line at `light` strength on paper, silver at `dark` strength on black (hairlines need more weight on light).
    static func ink(dark: Double, light: Double) -> Color {
        dyn(NSColor(white: 0.24, alpha: light), NSColor(white: 0.773, alpha: dark))
    }
}

private struct SilverCard: ViewModifier {
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 14).fill(Silver.card))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Silver.ink(dark: 0.28, light: 0.16), lineWidth: 1))
            .shadow(color: Silver.cardShadow, radius: 6, y: 2)
    }
}

private struct OnboardingOutlineButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(BrandFont.text(13, .medium)).foregroundStyle(Silver.white)
            .padding(.horizontal, 20).frame(height: 30)
            .overlay(Capsule().stroke(Silver.base.opacity(configuration.isPressed ? 0.4 : 0.85), lineWidth: 1))
    }
}

/// Label on the left, switch pinned to the trailing edge (same look as the Settings toggles).
private struct OnboardingTrailingSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.accessibilityHidden(true)
            Spacer(minLength: 12)
            Button { configuration.isOn.toggle() } label: {
                SilverSwitch(isOn: configuration.isOn).contentShape(Capsule())
                    .contentShape(.focusEffect, Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
            }
        }
    }
}

private struct OnboardingTextButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(BrandFont.text(13)).foregroundStyle(Silver.base.opacity(configuration.isPressed ? 0.5 : 0.9))
            .padding(.horizontal, 6).frame(height: 32).contentShape(Rectangle())
    }
}

/// Black stage with a faint silver glow, blueprint grid, corner ticks and a dimension line (the intro's drawing look).
private struct BlueprintBackground: View {
    var strong = false
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Silver.bg))
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                Gradient(colors: [Silver.glowA, Silver.glowB, Silver.glowEnd]),
                center: CGPoint(x: w * 0.49, y: h * 0.47), startRadius: 0, endRadius: w * 0.5))
            var grid = Path()
            var x: CGFloat = 40
            while x < w { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: h)); x += 40 }
            var y: CGFloat = 40
            while y < h { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: w, y: y)); y += 40 }
            ctx.stroke(grid, with: .color(Silver.ink(dark: strong ? 0.05 : 0.035, light: strong ? 0.085 : 0.06)), lineWidth: 0.5)
            let tick = Silver.ink(dark: 0.45, light: 0.55)
            var t = Path()
            let m: CGFloat = 24, top: CGFloat = 40, l: CGFloat = 12
            for (cx, cy, dx, dy) in [(m, top, 1.0, 1.0), (w - m, top, -1.0, 1.0), (m, h - m, 1.0, -1.0), (w - m, h - m, -1.0, -1.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                t.move(to: CGPoint(x: cx + dx * l, y: cy)); t.addLine(to: CGPoint(x: cx, y: cy)); t.addLine(to: CGPoint(x: cx, y: cy + dy * l))
            }
            ctx.stroke(t, with: .color(tick), lineWidth: 0.8)
            if !strong {
                var d = Path()
                let dy: CGFloat = 100
                d.move(to: CGPoint(x: 48, y: dy)); d.addLine(to: CGPoint(x: w - 48, y: dy))
                for tx in [48, w / 2, w - 48] as [CGFloat] { d.move(to: CGPoint(x: tx, y: dy - 3)); d.addLine(to: CGPoint(x: tx, y: dy + 3)) }
                ctx.stroke(d, with: .color(Silver.ink(dark: 0.16, light: 0.28)), lineWidth: 0.6)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct Aurora: View {
    let time: Double
    let blue: Color
    var body: some View {
        GeometryReader { g in
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    Ellipse().fill(RadialGradient(colors: [
                        (i == 1 ? Color.cyan : i == 2 ? Color.purple : blue).opacity(i == 1 ? 0.13 : 0.17), .clear
                    ], center: .center, startRadius: 8, endRadius: 175))
                    .frame(width: 550, height: 380)
                    .position(x: g.size.width * (0.23 + CGFloat(i) * 0.30) + CGFloat(48 * sin(time * 0.27 + Double(i) * 2)),
                              y: g.size.height * (0.31 + CGFloat(i % 2) * 0.4) + CGFloat(32 * sin(time * 0.19 + Double(i))))
                }
            }
        }.allowsHitTesting(false)
    }
}

private struct CheckStroke: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.width * 0.13, y: rect.height * 0.53))
            path.addLine(to: CGPoint(x: rect.width * 0.42, y: rect.height * 0.79))
            path.addLine(to: CGPoint(x: rect.width * 0.90, y: rect.height * 0.19))
        }
    }
}

private struct HelloOutline: Shape {
    static func glyphPath(_ greeting: String) -> CGPath {
        let base = BrandFont.nativeText(101) as CTFont
        let selected = CTFontCreateForString(base, greeting as CFString, CFRangeMake(0, greeting.utf16.count))
        let word = Array(greeting.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: word.count)
        CTFontGetGlyphsForCharacters(selected, word, &glyphs, word.count)
        let path = CGMutablePath()
        var x: CGFloat = 0
        for glyph in glyphs {
            if let letter = CTFontCreatePathForGlyph(selected, glyph, nil) {
                path.addPath(letter, transform: CGAffineTransform(translationX: x, y: 0))
            }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(selected, .horizontal, [glyph], &advance, 1)
            x += advance.width
        }
        return path
    }
    private static let english = glyphPath("Hello")
    private static let turkish = glyphPath("Merhaba")
    private static let chinese = glyphPath("你好")

    func path(in rect: CGRect) -> Path {
        let glyphPath: CGPath
        switch AppLanguage.current {
        case .en: glyphPath = Self.english
        case .tr: glyphPath = Self.turkish
        case .zhHans: glyphPath = Self.chinese
        }
        let bounds = glyphPath.boundingBoxOfPath
        guard !bounds.isNull, !bounds.isEmpty else { return Path() }
        let scale = min(rect.width / max(bounds.width, 1), rect.height / max(bounds.height, 1)) * 0.92
        var transform = CGAffineTransform(translationX: rect.midX - bounds.midX * scale,
                                          y: rect.midY + bounds.midY * scale)
            .scaledBy(x: scale, y: -scale)
        return Path(glyphPath.copy(using: &transform) ?? glyphPath)
    }
}

private struct HandwrittenHello: View {
    let progress: Double
    let fill: Double
    var body: some View {
        ZStack {
            HelloOutline().fill(.white.opacity(fill))
            HelloOutline().trim(from: 0, to: progress)
                .stroke(LinearGradient(colors: [.white, Color(red: 0.57, green: 0.79, blue: 1)], startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round))
                .shadow(color: .cyan.opacity(0.45), radius: 8)
        }
    }
}


private enum Motion {
    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    static func smooth(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        let x = clamp((t - start) / duration)
        return x * x * (3 - 2 * x)
    }
    static func spring(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        let x = clamp((t - start) / duration)
        return x == 1 ? 1 : 1 - exp(-7 * x) * cos(11 * x)
    }
    static func bezier(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ u: Double) -> CGPoint {
        let x = CGFloat(clamp(u)), q = 1 - x
        return CGPoint(x: q*q*q*a.x + 3*q*q*x*b.x + 3*q*x*x*c.x + x*x*x*d.x,
                       y: q*q*q*a.y + 3*q*q*x*b.y + 3*q*x*x*c.y + x*x*x*d.y)
    }
}

private struct MiniCursor: View {
    var body: some View {
        Path { p in
            p.move(to: CGPoint(x: 1, y: 1)); p.addLine(to: CGPoint(x: 1, y: 23))
            p.addLine(to: CGPoint(x: 6.5, y: 18)); p.addLine(to: CGPoint(x: 10, y: 26))
            p.addLine(to: CGPoint(x: 14, y: 24)); p.addLine(to: CGPoint(x: 10.5, y: 16))
            p.addLine(to: CGPoint(x: 18, y: 16)); p.closeSubpath()
        }
        .fill(.white).overlay {
            Path { p in
                p.move(to: CGPoint(x: 1, y: 1)); p.addLine(to: CGPoint(x: 1, y: 23))
                p.addLine(to: CGPoint(x: 6.5, y: 18)); p.addLine(to: CGPoint(x: 10, y: 26))
                p.addLine(to: CGPoint(x: 14, y: 24)); p.addLine(to: CGPoint(x: 10.5, y: 16))
                p.addLine(to: CGPoint(x: 18, y: 16)); p.closeSubpath()
            }.stroke(Color.black.opacity(0.88), lineWidth: 1.5)
        }
        .frame(width: 19, height: 27).shadow(color: .black.opacity(0.4), radius: 2, y: 2)
    }
}

private struct MiniAppWindow: View {
    let width: CGFloat
    let height: CGFloat
    let tint: Color
    let title: String
    var lifted = false
    var ghost = false
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach([Color(red: 1, green: 0.38, blue: 0.35), Color(red: 1, green: 0.75, blue: 0.30), Color(red: 0.35, green: 0.78, blue: 0.42)], id: \.self) { color in
                    Circle().fill(color).frame(width: 6, height: 6)
                }
                Spacer()
                Text(title).font(BrandFont.text(7, .medium)).foregroundStyle(.black.opacity(0.48))
                Spacer()
                Color.clear.frame(width: 26, height: 1)
            }
            .padding(.horizontal, 9).frame(height: 22)
            .background(.white.opacity(0.80))
            Rectangle().fill(.black.opacity(0.06)).frame(height: 1)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(0..<4, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2).fill(i == 1 ? tint.opacity(0.45) : Color.black.opacity(0.10))
                            .frame(width: CGFloat(21 + (i % 2) * 7), height: 4)
                    }
                    Spacer()
                }.padding(.top, 12).frame(width: max(35, width * 0.23))
                    .background(tint.opacity(0.065))
                VStack(alignment: .leading, spacing: 7) {
                    RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.24))
                        .frame(height: max(24, height * 0.30))
                    RoundedRectangle(cornerRadius: 2).fill(.black.opacity(0.14)).frame(width: width * 0.43, height: 4)
                    RoundedRectangle(cornerRadius: 2).fill(.black.opacity(0.09)).frame(width: width * 0.56, height: 3)
                    RoundedRectangle(cornerRadius: 2).fill(.black.opacity(0.09)).frame(width: width * 0.37, height: 3)
                    Spacer(minLength: 0)
                }.padding(11)
                Spacer(minLength: 0)
            }
            .background(Color(red: 0.98, green: 0.985, blue: 0.99))
        }
        .frame(width: width, height: height)
        .background(Color(red: 0.98, green: 0.985, blue: 0.99))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.90), lineWidth: 1))
        .shadow(color: .black.opacity(ghost ? 0.07 : lifted ? 0.28 : 0.19), radius: lifted ? 21 : 12, y: lifted ? 13 : 7)
        .opacity(ghost ? 0.62 : 1)
    }
}

private struct MiniDesktop: View {
    let scene: Int
    let time: Double
    let blue: Color
    private var reset: Double { 1 - Motion.smooth(time, 7.22, 0.48) }
    var body: some View {
        ZStack {
            desktopScene(at: time).opacity(reset)
            if reset < 1 {
                desktopScene(at: 0).opacity(1 - reset)
            }
        }
        .frame(width: 595, height: 252)
        .clipShape(RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.62), lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.black.opacity(0.12), lineWidth: 1).padding(2))
        .shadow(color: .black.opacity(0.16), radius: 15, y: 8)
        .accessibilityLabel(L("Tunluk feature animation", "Tunluk özellik animasyonu"))
    }
    private func desktopScene(at time: Double) -> some View {
        let focus = scene == 1 ? max(Motion.smooth(time, 1.0, 0.7) * (1 - Motion.smooth(time, 3.15, 0.8)),
                                     Motion.smooth(time, 4.1, 0.7) * (1 - Motion.smooth(time, 6.45, 0.7))) :
                    scene == 2 ? Motion.smooth(time, 1.0, 0.8) * (1 - Motion.smooth(time, 5.7, 1)) :
                                 Motion.smooth(time, 1.0, 0.8) * (1 - Motion.smooth(time, 5.7, 1))
        return ZStack {
            RoundedRectangle(cornerRadius: 17)
                .fill(LinearGradient(colors: [Color(red: 0.68, green: 0.76, blue: 0.83),
                                              Color(red: 0.49, green: 0.62, blue: 0.72),
                                              Color(red: 0.28, green: 0.42, blue: 0.55)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            LinearGradient(colors: [.white.opacity(0.30), .clear, Color(red: 0.18, green: 0.28, blue: 0.43).opacity(0.18)],
                           startPoint: .init(x: 0.12, y: 0), endPoint: .init(x: 0.87, y: 1))
                .clipShape(RoundedRectangle(cornerRadius: 17))
            Ellipse().fill(RadialGradient(colors: [.white.opacity(0.22), .clear], center: .center, startRadius: 5, endRadius: 235))
                .frame(width: 470, height: 300)
                .offset(x: -270 + CGFloat(time / 7.8) * 580, y: -55)
            desktopChrome
            Group {
                if scene == 1 { edge(at: time) }
                else if scene == 2 { layouts(at: time) }
                else { switcher(at: time) }
            }
        }
        .scaleEffect(1.01 + 0.045 * focus + 0.01 * sin(time * 0.45))
        .offset(x: CGFloat(-6 * focus + 3 * sin(time * 0.4)), y: CGFloat(2 * focus))
        .frame(width: 595, height: 252)
        .clipShape(RoundedRectangle(cornerRadius: 17))
        .compositingGroup()
    }
    private var desktopChrome: some View {
        ZStack {
            HStack(spacing: 7) {
                Image(systemName: "circle.grid.2x2.fill").font(BrandFont.text(7, .semibold))
                Text(L("Desktop", "Masaüstü")).font(BrandFont.text(7, .semibold))
                Spacer()
                Image(systemName: "wifi"); Image(systemName: "battery.100percent")
                Text("09:41").font(BrandFont.text(7, .medium))
            }
            .foregroundStyle(.white.opacity(0.85)).padding(.horizontal, 13)
            .frame(height: 20).background(.white.opacity(0.14))
            .frame(maxHeight: .infinity, alignment: .top)
            HStack(spacing: 7) {
                ForEach(0..<5, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 6).fill([
                        Color(red: 0.43, green: 0.66, blue: 0.86), Color(red: 0.83, green: 0.57, blue: 0.47),
                        Color(red: 0.66, green: 0.58, blue: 0.83), Color(red: 0.53, green: 0.75, blue: 0.66),
                        Color(red: 0.81, green: 0.72, blue: 0.48)][i])
                        .frame(width: 20, height: 20)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.45)))
                        .overlay(Image(systemName: ["folder.fill", "safari.fill", "note.text", "envelope.fill", "gearshape.fill"][i])
                            .font(BrandFont.text(10)).foregroundStyle(.white.opacity(0.88)))
                }
            }.padding(.horizontal, 9).padding(.vertical, 5)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.38)))
                .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 14)
        }
    }
    private func edge(at time: Double) -> some View {
        let grab = Motion.smooth(time, 0.75, 0.25)
        let drag = Motion.smooth(time, 1.05, 1.25)
        let snap = Motion.spring(time, 2.35, 0.65)
        let preview = Motion.smooth(time, 1.78, 0.32) * (1 - Motion.smooth(time, 2.43, 0.28))
        let secondIn = Motion.spring(time, 3.33, 0.56)
        let secondDrag = Motion.smooth(time, 4.15, 1.18)
        let secondSnap = Motion.spring(time, 5.40, 0.65)
        let secondPreview = Motion.smooth(time, 4.83, 0.3) * (1 - Motion.smooth(time, 5.47, 0.3))
        let from = CGPoint(x: 67, y: 6)
        let to = CGPoint(x: -205, y: -31)
        let path = Motion.bezier(from, CGPoint(x: 2, y: -19), CGPoint(x: -135, y: -39), to, drag)
        let x = path.x + CGFloat(snap) * (-143 - path.x)
        let y = path.y + CGFloat(snap) * (-9 - path.y)
        let cursor = Motion.bezier(CGPoint(x: 175, y: 59), CGPoint(x: 124, y: 29), CGPoint(x: 92, y: -10), CGPoint(x: 75, y: -60), grab)
        return ZStack {
            previewZone(width: 278, height: 184).offset(x: -145, y: -9)
                .opacity(preview).scaleEffect(0.95 + 0.05 * preview, anchor: .leading)
            previewZone(width: 278, height: 184).offset(x: 145, y: -9)
                .opacity(secondPreview)
            MiniAppWindow(width: 221 + CGFloat(snap) * 57, height: 151 + CGFloat(snap) * 33,
                          tint: blue, title: L("Documents", "Belgeler"), lifted: grab > 0.95 && snap < 0.95)
                .scaleEffect(1 + CGFloat(grab * (1 - min(snap, 1))) * 0.02)
                .offset(x: x, y: y)
            MiniCursor().scaleEffect(1 - 0.1 * grab * (1 - min(snap, 1)))
                .offset(x: cursor.x + CGFloat(drag) * (path.x - from.x),
                        y: cursor.y + CGFloat(drag) * (path.y - from.y))
                .opacity((1 - Motion.smooth(time, 2.45, 0.3)) * (1 - Motion.smooth(time, 3.3, 0.1)))
            edgeSecond(time: time, appear: secondIn, drag: secondDrag, snap: secondSnap)
            Circle().stroke(blue.opacity(0.5 * (1 - Motion.smooth(time, 2.5, 0.5))), lineWidth: 2)
                .frame(width: 18 + 58 * Motion.smooth(time, 2.37, 0.55), height: 18 + 58 * Motion.smooth(time, 2.37, 0.55))
                .offset(x: -275, y: -10).opacity(Motion.smooth(time, 2.35, 0.08))
            RoundedRectangle(cornerRadius: 6).fill(.orange).frame(width: 20, height: 20)
                .overlay(Image(systemName: "note.text").font(BrandFont.text(10)).foregroundStyle(.white))
                .offset(x: 2, y: 110 - 9 * sin(min(1, max(0, (time - 3.16) / 0.5)) * .pi))
                .opacity(Motion.smooth(time, 3.1, 0.1) * (1 - Motion.smooth(time, 4, 0.3)))
        }
    }
    private func edgeSecond(time: Double, appear: Double, drag: Double, snap: Double) -> some View {
        let width = CGFloat(218 + snap * 60)
        let height = CGFloat(148 + snap * 36)
        let x = CGFloat(24 + 121 * drag + (1 - appear) * 18)
        let y = CGFloat(73 - 82 * drag)
        return ZStack {
            MiniAppWindow(width: width, height: height, tint: .orange, title: L("Notes", "Notlar"),
                          lifted: drag > 0.1 && snap < 0.9)
                .scaleEffect(0.12 + 0.88 * appear).offset(x: x, y: y)
            // The cursor holds the window by the same point for the whole drag.
            let approach = CGFloat(1 - Motion.smooth(time, 3.65, 0.45))
            MiniCursor().offset(x: x + 6 + approach * 34, y: y - height / 2 + 12 + approach * 46)
                .opacity(Motion.smooth(time, 3.65, 0.22) * (1 - Motion.smooth(time, 5.48, 0.2)))
        }.opacity(appear)
    }
    private func layouts(at time: Double) -> some View {
        let grab = Motion.smooth(time, 0.65, 0.24)
        let drag = Motion.smooth(time, 0.96, 1.22)
        let snap = Motion.spring(time, 4.05, 0.66)
        let bar = Motion.spring(time, 1.48, 0.55) * (1 - Motion.smooth(time, 4.04, 0.26))
        let highlight = Motion.smooth(time, 3.15, 0.32)
        // Cursor first; the window hangs from it by a fixed grip point until it snaps.
        let hover = CGFloat(-50 * Motion.smooth(time, 2.45, 0.4) + 5 * highlight)
        let cursor = CGPoint(x: -18 + CGFloat(drag) * 83 + hover + CGFloat(1 - grab) * 26,
                             y: -29 - CGFloat(drag) * 68 + CGFloat(1 - grab) * 34)
        let grip = CGPoint(x: 22, y: -62)
        let path = CGPoint(x: cursor.x - grip.x - CGFloat(1 - grab) * 26,
                           y: cursor.y - grip.y - CGFloat(1 - grab) * 34)
        let x = path.x + CGFloat(snap) * (-180 - path.x)
        let y = path.y + CGFloat(snap) * (-9 - path.y)
        return ZStack {
            ForEach(0..<2, id: \.self) { i in
                let appear = Motion.spring(time, 4.52 + Double(i) * 0.30, 0.55)
                MiniAppWindow(width: 177, height: 184, tint: i == 0 ? .orange : .teal,
                              title: i == 0 ? L("Notes", "Notlar") : L("Mail", "Posta"), ghost: true)
                    .scaleEffect(0.84 + 0.16 * appear)
                    .offset(x: CGFloat(i == 0 ? 0 : 180), y: CGFloat(-9 + 20 * (1 - appear)))
                    .opacity(appear)
            }
            ForEach(0..<3, id: \.self) { i in
                previewZone(width: 177, height: 184).offset(x: CGFloat((i - 1) * 180), y: -9)
                    .opacity(Motion.smooth(time, 3.54 + Double(i) * 0.06, 0.3) * (1 - Motion.smooth(time, 4.12, 0.25)))
            }
            MiniAppWindow(width: 210 - CGFloat(snap) * 33, height: 140 + CGFloat(snap) * 44,
                          tint: .init(red: 0.50, green: 0.54, blue: 0.80), title: L("Workspace", "Çalışma Alanı"),
                          lifted: grab > 0.95 && snap < 0.95)
                .scaleEffect(1 + CGFloat(grab * (1 - min(snap, 1))) * 0.02)
                .offset(x: x, y: y)
            layoutBar(highlight: highlight, time: time).opacity(bar).offset(y: -91 - CGFloat(1 - bar) * 18)
            MiniCursor().scaleEffect(1 - grab * 0.1)
                .offset(x: cursor.x, y: cursor.y)
                .opacity(1 - Motion.smooth(time, 4.12, 0.28))
        }
    }
    private func previewZone(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 9).fill(blue.opacity(0.21))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(.white.opacity(0.85), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(blue.opacity(0.55), lineWidth: 1).padding(2))
            .frame(width: width, height: height)
    }
    private func layoutBar(highlight: Double, time: Double) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 5)
                    .fill(i == 1 ? blue.opacity(0.20 + 0.58 * highlight) : .white.opacity(0.16))
                    .frame(width: 43, height: 26)
                    .overlay(Image(systemName: ["rectangle.split.2x1", "rectangle.split.3x1",
                                                "rectangle.righthalf.filled", "rectangle.split.2x2"][i])
                        .font(BrandFont.text(12)).foregroundStyle(.white.opacity(0.9)))
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .stroke(.white.opacity(i == 1 ? 0.3 + 0.6 * highlight : 0.2), lineWidth: 1))
                    .offset(y: i == 1 ? -3 * highlight : 0)
                    .opacity(Motion.smooth(time, 1.48 + Double(i) * 0.07, 0.25))
            }
        }
        .padding(7).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.55)))
        .shadow(color: .black.opacity(0.17), radius: 10, y: 5)
    }
    private func switcher(at time: Double) -> some View {
        let show = Motion.spring(time, 0.80, 0.48) * (1 - Motion.smooth(time, 4.62, 0.42))
        let first = Motion.spring(time, 1.65, 0.48)
        let second = Motion.spring(time, 2.65, 0.48)
        let third = Motion.spring(time, 3.65, 0.48)
        let selection = CGFloat(first + second + third)
        let front = Motion.spring(time, 4.80, 0.65)
        return ZStack {
            MiniAppWindow(width: 231, height: 156, tint: .orange, title: L("Notes", "Notlar"))
                .offset(x: -124, y: -22).opacity(1 - 0.25 * front)
            MiniAppWindow(width: 244, height: 163, tint: .purple, title: L("Mail", "Posta"))
                .offset(x: 105, y: 18).opacity(1 - 0.25 * front)
            MiniAppWindow(width: 250, height: 168, tint: .init(red: 0.38, green: 0.69, blue: 0.72),
                          title: L("Documents", "Belgeler"), lifted: front > 0.7)
                .scaleEffect(0.95 + front * 0.13)
                .offset(x: -22, y: 9 - front * 23)
            HStack(spacing: 7) {
                ForEach(0..<4, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 5) {
                        RoundedRectangle(cornerRadius: 4).fill([Color.orange, .purple, .teal, blue][i].opacity(0.25))
                            .frame(width: 66, height: 42)
                            .overlay(alignment: .topLeading) {
                                VStack(alignment: .leading, spacing: 3) {
                                    RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.75)).frame(width: 29, height: 3)
                                    RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.55)).frame(width: 43, height: 3)
                                }.padding(7)
                            }
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 3).fill([Color.orange, .purple, .teal, blue][i])
                                .frame(width: 10, height: 10)
                            Text([L("Notes", "Notlar"), L("Mail", "Posta"), L("Documents", "Belgeler"), L("Browser", "Tarayıcı")][i])
                                .font(BrandFont.text(7, .medium)).foregroundStyle(.black.opacity(0.63))
                        }
                    }.padding(6).frame(width: 78, height: 76)
                        .scaleEffect(1 + 0.05 * max(0, 1 - abs(selection - CGFloat(i))))
                        .opacity(Motion.smooth(time, 0.87 + Double(i) * 0.08, 0.28))
                }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 9).stroke(blue, lineWidth: 2)
                    .frame(width: 78, height: 76).offset(x: selection * 85)
                    .padding(.leading, 0)
            }
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(0.72), lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 19, y: 10)
            .scaleEffect(0.94 + 0.06 * show).opacity(show)
            HStack(spacing: 8) {
                Text(L("Default shortcut", "Varsayılan kısayol"))
                    .font(BrandFont.text(12, .medium)).foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
                keycap("⌘", pressed: show > 0.1 && time < 4.7)
                keycap("tab", pressed: [1.65, 2.65, 3.65].contains { abs(time - $0) < 0.18 })
            }.offset(y: 98).opacity(Motion.smooth(time, 0.58, 0.3) * (1 - Motion.smooth(time, 4.78, 0.25)))
        }
    }
    private func keycap(_ label: String, pressed: Bool) -> some View {
        Text(label).font(BrandFont.text(label == "tab" ? 12 : 18, .medium))
            .foregroundStyle(.white.opacity(0.9)).frame(width: label == "tab" ? 51 : 35, height: 30)
            .background(LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.13)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.55), lineWidth: 1))
            .shadow(color: .black.opacity(0.30), radius: pressed ? 2 : 5, y: pressed ? 1 : 4)
            .offset(y: pressed ? 2 : 0)
    }
}

private extension Array {
    /// Outgoing step views are still evaluated during transitions with the new step value,
    /// so step-indexed lookups must never trap.
    subscript(clamped index: Int) -> Element { self[Swift.max(0, Swift.min(index, count - 1))] }
}

/// Hosts the bundled WebGL intro. Local file only; no network access is needed or allowed.
private struct IntroWebView: NSViewRepresentable {
    static let url: URL? = Bundle.main.url(forResource: "intro", withExtension: "html")
        ?? { let dev = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/intro/intro.html")
             return FileManager.default.fileExists(atPath: dev.path) ? dev : nil }()
    let finished: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "tunluk")
        // The page is transparent; give it the app's black so nothing white flashes.
        controller.addUserScript(WKUserScript(
            source: "window.tunlukLanguage='\(AppLanguage.current.rawValue)';document.documentElement.style.background='#080808';",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController = controller
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        if let url = Self.url { web.loadFileURL(url, allowingReadAccessTo: url) }
        return web
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "tunluk")
        nsView.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let finished: () -> Void
        init(finished: @escaping () -> Void) { self.finished = finished }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.body as? String == "introDone" { finished() }
        }
        // Page failed to load or its process died: show L("Start", "Başla") now instead of after the 22 s fallback.
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finished() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finished() }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finished() }
        // Never leave the bundled file.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let target = action.request.url
            let isIntro = target?.isFileURL == true
                && target?.standardizedFileURL.path == IntroWebView.url?.standardizedFileURL.path
            decisionHandler(isIntro ? .allow : .cancel)
        }
    }
}

/// The approved Tunluk mark (700-unit grid) as plain outlines: the four panes, outer corners following the r170 frame.
struct LogoLineArt: Shape {
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 700
        func pane(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                  tl: CGFloat, tr: CGFloat, br: CGFloat, bl: CGFloat) -> Path {
            let r = CGRect(x: rect.minX + x * k, y: rect.minY + y * k, width: w * k, height: h * k)
            let c = [tl, tr, br, bl].map { min($0 * k, min(r.width, r.height) / 2) }
            var p = Path()
            p.move(to: CGPoint(x: r.minX + c[0], y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - c[1], y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + c[1]), control: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c[2]))
            p.addQuadCurve(to: CGPoint(x: r.maxX - c[2], y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX + c[3], y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - c[3]), control: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + c[0]))
            p.addQuadCurve(to: CGPoint(x: r.minX + c[0], y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
            p.closeSubpath()
            return p
        }
        var path = Path()
        path.addPath(pane(0, 0, 446, 230, tl: 170, tr: 60, br: 60, bl: 60))
        path.addPath(pane(546, 0, 154, 230, tl: 60, tr: 170, br: 60, bl: 60))
        path.addPath(pane(0, 330, 300, 370, tl: 60, tr: 60, br: 60, bl: 170))
        path.addPath(pane(400, 330, 300, 370, tl: 60, tr: 60, br: 170, bl: 60))
        return path
    }
}
