import AppKit

BrandFont.register()

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
// Offscreen render hooks (tunluk_render_*) exist only in builds made with -Xswiftc -Dtunluk_dev
// (scripts/build_app.sh never does); release binaries contain none of them.
#if tunluk_dev
let devEnvironment = ProcessInfo.processInfo.environment
if let path = devEnvironment["TUNLUK_BENCH"] {
    app.finishLaunching()
    Bench.run(path)
}
let permissionRenderPath = devEnvironment["tunluk_render_permission_helper"].flatMap { $0.hasPrefix("/") ? $0 : nil }
let snapRenderPath = devEnvironment["tunluk_render_snap"].flatMap { $0.hasPrefix("/") ? $0 : nil }
if let snapRenderPath {
    Task { @MainActor in
        try? FileManager.default.createDirectory(atPath: snapRenderPath, withIntermediateDirectories: true)
        PreviewController.renderDebug(to: snapRenderPath + "/preview.png")
        SnapBarController.renderDebug(to: snapRenderPath + "/snapbar.png")
        app.terminate(nil)
    }
}
let appDelegate: AppDelegate?
if let path = devEnvironment["tunluk_render_assist"] {
    appDelegate = nil
    Task { @MainActor in
        do { try PlacementAssistController.render(to: path) }
        catch { fputs("Yerleştirme yardımı PNG: \(error)\n", stderr); exit(1) }
        exit(0)
    }
} else if let permissionRenderPath {
    appDelegate = nil
    Task { @MainActor in
        do { try PermissionHelper.renderDebug(to: permissionRenderPath) }
        catch { fputs("permission render failed: \(error)\n", stderr); exit(1) }
        exit(0)
    }
} else if snapRenderPath != nil {
    appDelegate = nil
} else if let videoPath = devEnvironment["tunluk_render_onboarding_video"],
          videoPath.hasPrefix("/") {
    appDelegate = nil
    Task { @MainActor in
        do { try OnboardingWindowController.renderVideo(to: videoPath) }
        catch { fputs("onboarding video failed: \(error)\n", stderr); exit(1) }
        exit(0)
    }
} else if let settingsRenderPath = devEnvironment["tunluk_render_settings"],
   settingsRenderPath.hasPrefix("/") {
    appDelegate = nil
    Task { @MainActor in
        SettingsWindowController.renderDebug(to: settingsRenderPath)
        OnboardingWindowController.renderDebug(to: settingsRenderPath)
        app.terminate(nil)
    }
} else if devEnvironment["tunluk_render_menu"] != nil {
    appDelegate = nil
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MainActor.assumeIsolated { MenuBarController.popUpDebug() } }
} else if let renderPath = devEnvironment["tunluk_render_switcher"],
   renderPath.hasPrefix("/") {
    appDelegate = nil
    Task { @MainActor in
        await WindowSwitcher.renderDebug(to: renderPath)
        app.terminate(nil)
    }
} else {
    appDelegate = AppDelegate()
    app.delegate = appDelegate
}
#else
let appDelegate: AppDelegate? = AppDelegate()
app.delegate = appDelegate
#endif
app.run()
