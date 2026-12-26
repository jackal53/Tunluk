import AppKit
import ApplicationServices
import os

let logger = Logger(subsystem: "com.jk.tunluk", category: "core")

final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var settings = Settings.shared
    private var drag: DragController!
    private var menuBar: MenuBarController!
    private var windowSwitcher: WindowSwitcher?
    private var keyboardTiling: KeyboardTilingController?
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

        if Permissions.isTrusted {
            if !OnboardingWindowController.shared.isNeeded {
                drag.start()
                keyboardTiling = KeyboardTilingController(settings: settings, drag: drag)
                keyboardTiling?.start()
                if keyboardTiling?.isInstalled == false { waitForTrust() }
            }
        } else {
            // The welcome window explains and asks for the permission itself.
            if !OnboardingWindowController.shared.isNeeded { PermissionHelper.shared.registerAccessibility() }
            waitForTrust()
        }
        middleScroll = MiddleScrollController(settings: settings)
        menuBar.refresh()
        logger.info("Tunluk launched, trusted=\(Permissions.isTrusted)")
        OnboardingWindowController.shared.showIfNeeded()
    }

    private func syncWithPermission() {
        if windowSwitcher == nil && !OnboardingWindowController.shared.isNeeded { windowSwitcher = WindowSwitcher() }
        windowSwitcher?.checkCommandTapHealth()
        if Permissions.isTrusted {
            if keyboardTiling == nil && !OnboardingWindowController.shared.isNeeded {
                keyboardTiling = KeyboardTilingController(settings: settings, drag: drag)
            }
            keyboardTiling?.start()
        } else {
            keyboardTiling?.stop()
        }
        middleScroll?.sync()
        if Permissions.isTrusted {
            if !drag.isRunning && !OnboardingWindowController.shared.isNeeded { drag.start() }
            // An event tap can fail right after a grant; retry for a while until everything is running.
            let running = drag.isRunning && keyboardTiling?.isInstalled != false && middleScroll?.needsRetry != true
            if OnboardingWindowController.shared.isNeeded || running || trustedRetries >= 20 {
                trustTimer?.invalidate(); trustTimer = nil; trustedRetries = 0
            } else {
                trustedRetries += 1
                waitForTrust()
            }
        } else {
            trustedRetries = 0
            drag.stop()
            waitForTrust()
        }
        menuBar.refresh()
    }

    /// Only runs while permission is missing.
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
