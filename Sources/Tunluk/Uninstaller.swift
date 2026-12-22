import AppKit
import ServiceManagement
import TunlukCore

/// L("Uninstall Tunluk", "Tunluk'u kaldır"): removes the app and everything it left on this Mac, after confirmation.
/// Files go to the Trash (recoverable), never deleted outright.
@MainActor
enum Uninstaller {
    static let bundleIDs = ["com.jk.tunluk"]

    /// Leftovers in the user's Library that belong to Tunluk and exist right now.
    static func leftovers() -> [URL] {
        let lib = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        var paths: [String] = []
        for id in bundleIDs {
            paths += ["Preferences/\(id).plist", "Caches/\(id)", "WebKit/\(id)", "HTTPStorages/\(id)",
                      "HTTPStorages/\(id).binarycookies", "Saved Application State/\(id).savedState",
                      "Application Support/\(id)"]
        }
        paths += ["Application Support/tunluk", "Logs/tunluk"]
        return paths.map { lib.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func confirmAndRun() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("Completely uninstall Tunluk?", "Tunluk tamamen kaldırılsın mı?")
        alert.informativeText = L("Tunluk will remove the app, your settings and cache, its login item, and Accessibility and Screen Recording permissions. Files can be recovered until you empty the Trash. Tunluk will then quit.", """
        Şunlar kaldırılacak:
        • Uygulamanın kendisi
        • Tüm ayarların ve önbellek dosyaları
        • Girişte açılma kaydı
        • Erişilebilirlik ve Ekran Kaydı izinleri

        Dosyalar Çöp Sepeti'ne taşınır; Çöp'ü boşaltana kadar geri alınabilir. Tunluk ardından kapanır.
        """)
        alert.addButton(withTitle: L("Uninstall", "Kaldır")).hasDestructiveAction = true
        alert.addButton(withTitle: L("Cancel", "Vazgeç"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run()
    }

    private static let flow = UninstallFlow()

    static func run() {
        // Written in `prepare` and read in the completion; both run on the main thread, prepare first
        // (flow.run calls prepare synchronously, before any worker/trash step is scheduled).
        var settingFailures: [String] = []
        flow.run(bundleIDs: bundleIDs, runner: ResetRunner(), trash: AppTrash(),
                 worker: .global(qos: .userInitiated), prepare: {
            settingFailures = SystemWindowAppearance.restoreOnUninstall().compactMap { r in
                if case .failed(let why, let command) = r.outcome {
                    let name = r.id == .tiledMargins
                        ? L("Tiled window margins", "Döşenmiş pencere boşlukları")
                        : L("Window corner radius", "Pencere köşe yarıçapı")
                    return "\(name): \(why)\n  Terminal: \(command)"
                }
                return nil
            }
            try? SMAppService.mainApp.unregister()
        }, cleanup: scheduleCleanup) { result in
            if !settingFailures.isEmpty {
                let a = NSAlert()
                a.messageText = L("Some macOS settings couldn’t be restored", "Bazı macOS ayarları geri yüklenemedi")
                a.informativeText = L("Restore these by hand in Terminal:\n", "Bunları Terminal'de elle geri yükleyin:\n")
                    + settingFailures.joined(separator: "\n")
                a.runModal()
            }
            if let error = result.trashError {
                let a = NSAlert()
                a.messageText = L("Some files couldn’t be moved", "Bazı dosyalar taşınamadı")
                a.informativeText = error.localizedDescription
                a.runModal()
            }
            NSApp.terminate(nil)
        }
    }

    private struct ResetRunner: ProcessRunning {
        func run(executable: String, arguments: [String], timeout: TimeInterval) -> ProcessResult {
            let service = arguments[1]
            let p = Process()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = arguments
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            let deadline = DispatchTime.now() + timeout
            let finished = DispatchSemaphore(value: 0)
            p.terminationHandler = { _ in finished.signal() }
            do {
                try p.run()
                guard finished.wait(timeout: deadline) == .success else {
                    if p.isRunning { p.terminate() }
                    NSLog("Permission reset timed out at %@", service)
                    return .timedOut
                }
                if p.terminationStatus != 0 || p.terminationReason != .exit {
                    NSLog("Permission reset failed for %@ (status %d)", service, p.terminationStatus)
                }
                return .exited(p.terminationStatus)
            } catch {
                NSLog("Could not start permission reset for %@: %@", service, error.localizedDescription)
                return .failedToStart
            }
        }
    }

    private struct AppTrash: TrashMoving {
        func moveToTrash(completion: @escaping (Error?) -> Void) {
            MainActor.assumeIsolated {
                for id in bundleIDs { UserDefaults.standard.removePersistentDomain(forName: id) }
                UserDefaults.standard.synchronize()
                var items = leftovers()
                let app = Bundle.main.bundleURL
                // Only our own app, and never from a disk image (read-only, not ours to remove).
                if app.pathExtension == "app", Bundle.main.bundleIdentifier == bundleIDs.first,
                   !app.path.hasPrefix("/Volumes/") { items.append(app) }
                NSWorkspace.shared.recycle(items) { _, error in completion(error) }
            }
        }
    }

    private static func scheduleCleanup() {
        // cfprefsd writes back an empty plist after the domain is removed; delete those
        // (empty) files once Tunluk has exited.
        let prefs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        let files = bundleIDs.map { prefs.appendingPathComponent("\($0).plist").path }
        let cleanup = Process()
        cleanup.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Paths are passed as arguments, never put into the command text.
        cleanup.arguments = UninstallPlan.cleanupArguments(files: files)
        try? cleanup.run()
    }
}
