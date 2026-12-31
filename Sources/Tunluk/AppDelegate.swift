import AppKit
import ApplicationServices
import TunlukCore
import os

let logger = Logger(subsystem: "com.jk.tunluk", category: "core")

final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var settings = Settings.shared
    private var drag: DragController!
    private var menuBar: MenuBarController!
    private var windowSwitcher: WindowSwitcher?
    private var keyboardTiling: KeyboardTilingController?
    private var keyboardSetting = false
    private var trustTimer: Timer?
    private var trustedRetries = 0
    private var middleScroll: MiddleScrollController?
    private var pauseController: PauseController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        drag = DragController(settings: settings)
        menuBar = MenuBarController(settings: settings, drag: drag)
        menuBar.canPlace = { [weak self] pid in self?.keyboardTiling?.canPlace(pid: pid) ?? false }
        menuBar.place = { [weak self] pid, zone in self?.keyboardTiling?.placeFocusedWindow(pid: pid, zone: zone) != nil }
        pauseController = PauseController(settings: settings)
        if !OnboardingWindowController.shared.isNeeded { windowSwitcher = WindowSwitcher() }

        // Posted by the system whenever the Accessibility allow-list changes,
        // so permission loss is noticed without polling.
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.syncWithPermission() }
        }

        // While the setup is open Tunluk stays inactive; it switches on when the setup ends.
        NotificationCenter.default.addObserver(
            forName: OnboardingWindowController.finishedNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.syncWithPermission() }

        middleScroll = MiddleScrollController(settings: settings)
        middleScroll?.onEnablementChanged = { [weak self] in
            self?.trustedRetries = 0
            self?.syncWithPermission()
        }
        // Add or remove the keyboard tap as soon as the setting (or Tunluk itself) is switched.
        keyboardSetting = settings.keyboardTiling && settings.enabled
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            guard let self else { return }
            let on = self.settings.keyboardTiling && self.settings.enabled
            guard on != self.keyboardSetting else { return }
            self.keyboardSetting = on
            self.trustedRetries = 0
            // Next turn of the run loop: this can fire in the middle of a setter.
            DispatchQueue.main.async { self.syncWithPermission() }
        }
        // Observe trust silently, even after setup was skipped or permission was revoked.
        syncWithPermission()
        logger.info("Tunluk launched, trusted=\(Permissions.isTrusted)")
        OnboardingWindowController.shared.showIfNeeded()
    }

    private func syncWithPermission() {
        if windowSwitcher == nil && !OnboardingWindowController.shared.isNeeded { windowSwitcher = WindowSwitcher() }
        windowSwitcher?.checkCommandTapHealth()
        let trusted = Permissions.isTrusted
        middleScroll?.sync(trusted: trusted)
        if trusted {
            if keyboardTiling == nil && !OnboardingWindowController.shared.isNeeded {
                keyboardTiling = KeyboardTilingController(settings: settings, drag: drag)
                keyboardTiling?.onRevoked = { [weak self] in self?.syncWithPermission() }
            }
            // The object also serves the menu's window actions; only the tap depends on the setting.
            let wantsKeys = InputTapPolicy.keyboardWanted(enabled: settings.enabled, setting: settings.keyboardTiling,
                                                          trusted: trusted,
                                                          setupPending: OnboardingWindowController.shared.isNeeded)
            if wantsKeys { keyboardTiling?.start() } else { keyboardTiling?.stop() }
            if !drag.isRunning && !OnboardingWindowController.shared.isNeeded { drag.start() }
            // An event tap can fail right after a grant; retry for a while until everything is running.
            let running = drag.isRunning && middleScroll?.isReady == true
                && InputTapPolicy.ready(wanted: wantsKeys, installed: keyboardTiling?.isInstalled == true)
            if OnboardingWindowController.shared.isNeeded || running || trustedRetries >= 20 {
                trustTimer?.invalidate(); trustTimer = nil; trustedRetries = 0
            } else {
                trustedRetries += 1
                waitForTrust()
            }
        } else {
            keyboardTiling?.stop()
            trustedRetries = 0
            drag.stop()
            waitForTrust()
        }
        menuBar.refresh()
    }

    /// Wait for permission, then retry failed installations for at most 20 ticks.
    private func waitForTrust() {
        guard trustTimer == nil else { return }
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            guard Permissions.isTrusted else { return }
            self?.syncWithPermission()
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        trustTimer = t
    }

    func applicationWillTerminate(_ notification: Notification) {
        EdgeTap.restoreAssociation()   // never leave the cursor detached from the mouse
        keyboardTiling?.stop()
    }
}
