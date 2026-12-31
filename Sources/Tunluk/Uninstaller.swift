import AppKit
import ServiceManagement
import TunlukCore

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
        alert.informativeText = L(
            "Tunluk will try to move the app and its support files to the Trash, remove its login item and reset Accessibility, Screen Recording, Input Monitoring and event posting permissions. After a successful move, settings will be erased. Only files moved to the Trash can be restored before it is emptied. Tunluk will then quit.",
            "Tunluk uygulamayı ve destek dosyalarını Çöp Sepeti’ne taşımayı, giriş öğesini kaldırmayı ve Erişilebilirlik, Ekran Kaydı, Giriş İzleme ve olay gönderme izinlerini sıfırlamayı deneyecek. Taşıma başarılı olursa ayarlar silinecek. Yalnızca Çöp Sepeti’ne taşınan dosyalar sepet boşaltılana kadar geri alınabilir. Ardından Tunluk kapanacak.",
            "Tunluk 将尝试把应用及其支持文件移到废纸篓，移除登录项，并重置辅助功能、屏幕录制、输入监控和发送事件权限。移动成功后将清除设置。清倒废纸篓前只能恢复已移入的文件。随后 Tunluk 将退出。")
        alert.addButton(withTitle: L("Uninstall", "Kaldır")).hasDestructiveAction = true
        alert.addButton(withTitle: L("Cancel", "Vazgeç"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run()
    }

    private static let flow = UninstallFlow()

    private static func prepareRemoval() -> Bool {
        while true {
            let results = SystemWindowAppearance.restore(SystemSettingID.allCases)
            let failures = results.compactMap { entry -> (message: String, command: String?)? in
                if entry.outcome == .leftUnverifiable {
                    return (SystemWindowAppearance.name(entry.id) + " — " +
                            L("Recovery could not be verified. The current value was kept.",
                              "Geri yükleme doğrulanamadı. Mevcut değer korundu.",
                              "无法验证恢复结果。已保留当前值。"), nil)
                }
                guard case .failed(let why, let command) = entry.outcome else { return nil }
                return ("\(SystemWindowAppearance.name(entry.id)): \(why)\n\(command)", command)
            }
            if failures.isEmpty { return true }
            let commands = failures.compactMap { $0.command }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("Some macOS settings couldn’t be restored", "Bazı macOS ayarları geri yüklenemedi", "部分 macOS 设置无法还原")
            alert.informativeText = failures.map { $0.message }.joined(separator: "\n\n")
                + L("\n\nUninstalling anyway will discard the recovery records.",
                    "\n\nYine de kaldırırsan geri yükleme kayıtları silinecek.",
                    "\n\n如果仍要卸载，恢复记录将被丢弃。")
            alert.addButton(withTitle: L("Retry", "Yeniden dene", "重试"))
            alert.addButton(withTitle: L("Copy commands", "Komutları kopyala", "拷贝命令")).isEnabled = !commands.isEmpty
            alert.addButton(withTitle: L("Cancel", "Vazgeç")).keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: L("Uninstall anyway", "Yine de kaldır", "仍要卸载")).hasDestructiveAction = true
            while true {
                let response = alert.runModal()
                if response == .alertFirstButtonReturn { break }
                if response == .alertSecondButtonReturn {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(commands.joined(separator: "\n"), forType: .string)
                    continue
                }
                return response.rawValue == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3
            }
        }
    }

    static func run() {
        guard let target = eligibleTarget() else {
            let alert = NSAlert()
            alert.messageText = L("Cannot uninstall this copy", "Bu kopya kaldırılamıyor", "无法卸载此副本")
            alert.informativeText = L("Open the original Tunluk app on your startup disk and try again.",
                                      "Başlangıç diskindeki özgün Tunluk uygulamasını açıp tekrar dene.",
                                      "请打开启动磁盘上的原始 Tunluk 应用并重试。")
            alert.runModal()
            return
        }
        let blockedTitle = L("Tunluk can’t be moved to the Trash", "Tunluk Çöp Sepeti’ne taşınamıyor", "无法将 Tunluk 移到废纸篓")
        let blockedText = L("Nothing was changed. Make sure Tunluk is in Applications and not locked, then open it again and retry.",
                            "Hiçbir şey değiştirilmedi. Tunluk’un Uygulamalar klasöründe ve kilitsiz olduğunu kontrol et, yeniden açıp tekrar dene.",
                            "未做任何更改。请确认 Tunluk 位于“应用程序”文件夹且未锁定，然后重新打开并重试。")
        let loginWarning = L("Could not remove the login item. Check System Settings → General → Login Items.",
                             "Giriş öğesi kaldırılamadı. Sistem Ayarları → Genel → Giriş Öğeleri bölümünü kontrol et.",
                             "无法移除登录项。请检查系统设置 → 通用 → 登录项。")
        // Resolve strings before removing the language preference.
        let warning = L("Uninstall issues", "Kaldırma sırasında sorun oluştu", "卸载时遇到问题")
        let resetWarning = L("Could not confirm permission resets. Check System Settings → Privacy & Security.",
                             "İzinlerin sıfırlandığı doğrulanamadı. Sistem Ayarları → Gizlilik ve Güvenlik bölümünü kontrol et.",
                             "无法确认权限是否已重置。请检查系统设置 → 隐私与安全性。")
        let names: [ResetService: String] = [
            .accessibility: L("Accessibility", "Erişilebilirlik", "辅助功能"),
            .screenCapture: L("Screen Recording", "Ekran Kaydı", "屏幕录制"),
            .listenEvent: L("Input Monitoring", "Giriş İzleme", "输入监控"),
            .postEvent: L("Event posting", "Olay gönderme", "发送事件")
        ]
        flow.run(bundleIDs: bundleIDs, runner: ResetRunner(), trash: AppTrash(target: target),
                 worker: .global(qos: .userInitiated), prepare: {
            SystemWindowAppearance.uninstalling = true
            guard prepareRemoval() else {
                SystemWindowAppearance.uninstalling = false
                return false
            }
            return true
        }, removeLoginItem: {
            // Unregistering an item that was never registered throws, which is not a failure.
            let status = SMAppService.mainApp.status
            if status == .enabled || status == .requiresApproval { try SMAppService.mainApp.unregister() }
        }, onBlocked: {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = blockedTitle
            a.informativeText = blockedText
            a.runModal()
        }, cleanup: clearPreferences) { result in
            var issues: [String] = []
            if let error = result.trashError {
                issues.append(L("Some files couldn’t be moved", "Bazı dosyalar taşınamadı", "部分文件无法移动") + "\n" + error.localizedDescription)
            }
            if let error = result.loginItemError { issues.append(loginWarning + "\n" + error.localizedDescription) }
            let failed = result.failedServices.map { names[$0] ?? $0.rawValue }
            if !failed.isEmpty { issues.append(resetWarning + "\n" + failed.joined(separator: ", ")) }
            if !issues.isEmpty {
                let a = NSAlert()
                a.messageText = warning
                a.informativeText = issues.joined(separator: "\n\n")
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

    private struct Target: Equatable {
        let url: URL
        let device: UInt64
        let inode: UInt64
    }

    private static func eligibleTarget() -> Target? {
        let app = Bundle.main.bundleURL.standardizedFileURL
        guard app.pathExtension == "app", Bundle.main.bundleIdentifier == bundleIDs.first,
              !app.path.hasPrefix("/Volumes/"),
              !app.resolvingSymlinksInPath().path.hasPrefix("/Volumes/"),
              let attrs = try? FileManager.default.attributesOfItem(atPath: app.path),
              attrs[.type] as? FileAttributeType == .typeDirectory,
              let device = attrs[.systemNumber] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber,
              let info = FileManager.default.contents(atPath: app.appendingPathComponent("Contents/Info.plist").path),
              let metadata = try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              metadata["CFBundleIdentifier"] as? String == bundleIDs.first else { return nil }
        return Target(url: app, device: device.uint64Value, inode: inode.uint64Value)
    }

    private struct AppTrash: TrashMoving {
        let target: Target

        func canMoveToTrash() -> Bool {
            Trashability(app: target.url).movable
        }

        func moveToTrash(completion: @escaping (Error?) -> Void) {
            MainActor.assumeIsolated {
                let failure = NSError(domain: "Tunluk.Uninstall", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: L("Could not verify the move to Trash. Settings were kept.",
                                                "Çöp Sepeti’ne taşıma doğrulanamadı. Ayarlar korundu.",
                                                "无法确认应用已移到废纸篓。已保留设置。")
                ])
                guard eligibleTarget() == target else { completion(failure); return }
                // Keep the recovery plist in place even if recycle only partially succeeds.
                let items = leftovers().filter { $0.deletingLastPathComponent().lastPathComponent != "Preferences" }
                let app = target.url
                NSWorkspace.shared.recycle(items + [app]) { moved, error in
                    DispatchQueue.main.async {
                        if let error { completion(error); return }
                        guard moved[app] != nil, !FileManager.default.fileExists(atPath: app.path) else {
                            completion(failure)
                            return
                        }
                        completion(nil)
                    }
                }
            }
        }
    }

    private static func clearPreferences() {
        for id in bundleIDs { UserDefaults.standard.removePersistentDomain(forName: id) }
        UserDefaults.standard.synchronize()
    }
}
