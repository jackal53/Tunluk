import AppKit
import ScreenCaptureKit
import TunlukCore

private struct ScreenCapturePermission: PermissionProviding {
    var screenCaptureGranted: Bool { CGPreflightScreenCaptureAccess() }
}

/// Used from the main thread only; the capture task hops back to the main actor.
final class WindowSwitcherPreviewCache {
    static let shared = WindowSwitcherPreviewCache()
    private lazy var gate = PreviewGate<CGWindowID, NSImage>(permission: ScreenCapturePermission()) { [weak self] in
        self?.stopCapture()
        self?.recentContent = nil
    }
    private var captureTask: Task<Void, Never>?
    private var recentContent: SCShareableContent?
    private var contentTime: TimeInterval = 0

    func image(for id: CGWindowID) -> NSImage? {
        gate.image(for: id)
    }

    func refresh(ids: Set<CGWindowID>, update: @escaping (CGWindowID, NSImage) -> Void) {
        guard gate.hasAccess() else { return }
        gate.retainOnly(ids)
        guard captureTask == nil else { return }
        if #available(macOS 14, *) {
            let currentGeneration = gate.generation
            captureTask = Task { @MainActor in
                defer {
                    if self.gate.generation == currentGeneration { self.captureTask = nil }
                }
                await Self.capture(cache: self, ids: ids, generation: currentGeneration) { id, image in
                    guard self.gate.store(image, for: id, generation: currentGeneration) else { return }
                    update(id, image)
                }
            }
        }
    }

    @MainActor static func captureForRender(ids: Set<CGWindowID>) async -> [CGWindowID: NSImage] {
        guard shared.gate.hasAccess(), #available(macOS 14, *) else { return [:] }
        let generation = shared.gate.generation
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await capture(cache: shared, ids: ids, generation: generation) { id, image in
                    shared.gate.store(image, for: id, generation: generation)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            await group.next()
            group.cancelAll()
        }
        return shared.gate.images(for: ids)
    }

    @MainActor static func captureSelected(id: CGWindowID) async -> NSImage? {
        guard shared.gate.hasAccess(), id < 0xF0000000, #available(macOS 14, *) else { return nil }
        let cache = shared
        let generation = cache.gate.generation
        let content: SCShareableContent?
        if let recent = cache.recentContent, ProcessInfo.processInfo.systemUptime - cache.contentTime < 2,
           recent.windows.contains(where: { $0.windowID == id }) {
            content = recent
        } else {
            do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
            catch { cache.noteCaptureError(error); return nil }
        }
        guard !Task.isCancelled, cache.gate.generation == generation, cache.gate.hasAccess(),
              let content,
              let window = content.windows.first(where: { $0.windowID == id }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let size = filter.contentRect.size
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.capturesAudio = false
        let pixelWidth = max(1, size.width * scale)
        let pixelHeight = max(1, size.height * scale)
        let fit = min(1, 1280 / max(pixelWidth, pixelHeight))
        config.width = max(1, Int((pixelWidth * fit).rounded()))
        config.height = max(1, Int((pixelHeight * fit).rounded()))
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.showsCursor = false
        let raw: CGImage
        do { raw = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }
        catch { cache.noteCaptureError(error); return nil }
        guard let cgImage = await Task.detached(priority: .userInitiated, operation: { trimmed(raw) }).value else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        guard !Task.isCancelled, cache.gate.store(image, for: id, generation: generation) else { return nil }
        return image
    }
    /// Crops transparent margins (SCK sometimes returns the window in one corner of a larger
    /// canvas, e.g. on mixed-scale displays). Returns nil for a fully transparent image.
    nonisolated private static func trimmed(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let box: CGRect? = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return CGRect(x: 0, y: 0, width: width, height: height)
            }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            var minX = width, minY = height, maxX = -1, maxY = -1
            for y in 0..<height {
                let row = y * width * 4
                for x in 0..<width where buffer[row + x * 4 + 3] > 8 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
            guard maxX >= 0 else { return nil }
            // Buffer rows are top-down, same as CGImage cropping coordinates.
            return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
        guard let box else { return nil }
        if box.width >= CGFloat(width) - 2 && box.height >= CGFloat(height) - 2 { return image }
        guard box.width > 16, box.height > 16 else { return nil }
        guard box.width * box.height < CGFloat(width * height) * 0.85 else { return image }
        // Crop even when the content keeps a similar shape (e.g. a video drawn in one corner of a full-screen window).
        return image.cropping(to: box) ?? image
    }

    @available(macOS 14, *)
    @MainActor private static func capture(cache: WindowSwitcherPreviewCache, ids: Set<CGWindowID>,
                                           generation: Int, update: (CGWindowID, NSImage) -> Void) async {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            // The permission check can lag behind a revocation; the capture API itself reports it.
            if (error as NSError).code == SCStreamError.userDeclined.rawValue { cache.gate.purge() }
            return
        }
        guard !Task.isCancelled, cache.gate.hasAccess(), cache.gate.generation == generation else { return }
        shared.recentContent = content
        shared.contentTime = ProcessInfo.processInfo.systemUptime
        for window in content.windows where ids.contains(window.windowID) {
            if Task.isCancelled { return }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let size = filter.contentRect.size
            let pixelScale = CGFloat(filter.pointPixelScale)
            let pixelWidth = max(1, size.width * pixelScale)
            let pixelHeight = max(1, size.height * pixelScale)
            let scale = min(1, 640 / max(pixelWidth, pixelHeight))
            let config = SCStreamConfiguration()
            config.capturesAudio = false
            config.width = max(1, Int((pixelWidth * scale).rounded()))
            config.height = max(1, Int((pixelHeight * scale).rounded()))
            config.scalesToFit = true
            config.preservesAspectRatio = true
            config.showsCursor = false
            let raw: CGImage
            do { raw = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }
            catch { shared.noteCaptureError(error); continue }
            if Task.isCancelled { return }
            guard let cgImage = await Task.detached(priority: .userInitiated, operation: { trimmed(raw) }).value else { continue }
            guard !Task.isCancelled else { return }
            update(window.windowID, NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
        }
    }

    /// The permission check can lag behind a revocation; the capture API itself reports it.
    fileprivate func noteCaptureError(_ error: Error) {
        if #available(macOS 12.3, *), (error as NSError).code == SCStreamError.userDeclined.rawValue { gate.purge() }
    }

    /// Invalidate in-flight writes and release both images and the window catalogue.
    func endSession() {
        gate.purge()
    }

    private func stopCapture() {
        captureTask?.cancel()
        captureTask = nil
    }
}
