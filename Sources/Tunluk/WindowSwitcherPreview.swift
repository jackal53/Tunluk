import AppKit
import ScreenCaptureKit
import TunlukCore

private struct ScreenCapturePermission: PermissionProviding {
    var screenCaptureGranted: Bool { CGPreflightScreenCaptureAccess() }
}

/// Used from the main thread only; the capture task hops back to the main actor.
final class WindowSwitcherPreviewCache {
    static let shared = WindowSwitcherPreviewCache()
    // A denial blocks every active panel until its session ends, even when
    // the system preflight result still lags behind a capture error.
    private static let sessions = NSHashTable<WindowSwitcherPreviewCache>.weakObjects()
    private var denied = false
    private var permissionTimer: Timer?
    private var sharingCheck: Task<Void, Never>?
    private var onEvict: ((CGWindowID) -> Void)?
    var overlay: (id: CGWindowID, hide: () -> Void)?

    private func block(_ ids: Set<CGWindowID>) {
        gate.block(ids) { id in
            self.onEvict?(id)
            if self.overlay?.id == id { self.overlay?.hide() }
        }
    }

    // Batch only displayed candidates, including an overlay without a thumbnail.
    private func checkSharing() {
        guard sharingCheck == nil else { return }
        var ids = gate.cachedIDs
        if let overlay { ids.insert(overlay.id) }
        guard !ids.isEmpty else { return }
        sharingCheck = Task { @MainActor in
            let allowed = await Self.capturable(ids)
            guard !Task.isCancelled else { return }
            self.sharingCheck = nil
            self.block(ids.subtracting(allowed))
        }
    }

    @MainActor private func validate(_ id: CGWindowID, generation: Int) async -> Bool {
        guard !Task.isCancelled, generation == gate.generation, !gate.isBlocked(id) else { return false }
        let allowedIDs = await Self.capturable([id])
        guard !Task.isCancelled, generation == gate.generation, allowed(), !gate.isBlocked(id) else { return false }
        guard allowedIDs.contains(id) else { block([id]); return false }
        return true
    }

    /// Join the denial broadcast before catalog collection. Permission checks and
    /// the timer remain lazy until a panel actually requests a capture.
    func beginSession() {
        Self.sessions.add(self)
    }

    private func allowed() -> Bool {
        guard !denied else { return false }
        if permissionTimer == nil {
            beginSession()
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                guard self.allowed() else { return }
                self.checkSharing()
                if self.recentContent != nil, ProcessInfo.processInfo.systemUptime - self.contentTime >= 2 {
                    self.recentContent = nil
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            permissionTimer = timer
        }
        return gate.hasAccess()
    }

    private func revoke() {
        guard !denied, permissionTimer != nil else { return }
        for cache in Self.sessions.allObjects {
            cache.denied = true
            cache.permissionTimer?.invalidate()
            cache.permissionTimer = nil
            cache.gate.purge()
        }
        NotificationCenter.default.post(name: Notification.Name("TunlukPreviewRevoked"), object: nil)
    }

    // Per session. UI clients drop the same thumbnails on eviction.
    private typealias Gate = PreviewGate<CGWindowID, NSImage>
    private lazy var gate = Gate(permission: ScreenCapturePermission(), byteLimit: 48 * 1024 * 1024) { [weak self] in
        self?.stopCapture()
        self?.sharingCheck?.cancel()
        self?.sharingCheck = nil
        self?.onEvict = nil
        self?.overlay = nil
        self?.recentContent = nil
        self?.revoke()
    }
    private var captureTask: Task<Void, Never>?
    private var recentContent: SCShareableContent?
    private var contentTime: TimeInterval = 0

    func image(for id: CGWindowID) -> NSImage? {
        // All writers start a monitored session. Before that, no bitmap exists.
        guard permissionTimer != nil, !denied else { return nil }
        return gate.image(for: id)
    }

    func refresh(ids: Set<CGWindowID>, update: @escaping (CGWindowID, NSImage?) -> Void) {
        // A newer request owns the callback and the window list. Invalidate the
        // old task before eviction so its completions cannot reinsert removed IDs.
        if captureTask != nil {
            gate.cancel()
            stopCapture()
        }
        guard !ids.isEmpty || permissionTimer != nil, allowed() else { return }
        let evict: (CGWindowID) -> Void = { update($0, nil) }
        onEvict = evict
        gate.retainOnly(ids, onEvict: evict)
        guard !ids.isEmpty else {
            recentContent = nil
            return
        }
        if #available(macOS 14, *) {
            let currentGeneration = gate.generation
            captureTask = Task { @MainActor in
                defer {
                    if self.gate.generation == currentGeneration { self.captureTask = nil }
                }
                await Self.capture(cache: self, ids: ids, generation: currentGeneration) { id, image, bytes in
                    guard self.gate.store(image, for: id, generation: currentGeneration,
                                          bytes: bytes, onEvict: evict) else { return }
                    update(id, image)
                }
            }
        }
    }

    @MainActor static func captureForRender(ids: Set<CGWindowID>) async -> [CGWindowID: NSImage] {
        guard shared.allowed(), #available(macOS 14, *) else { return [:] }
        let generation = shared.gate.generation
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await capture(cache: shared, ids: ids, generation: generation) { id, image, bytes in
                    shared.gate.store(image, for: id, generation: generation, bytes: bytes)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            await group.next()
            group.cancelAll()
        }
        guard generation == shared.gate.generation else { return [:] }
        return shared.gate.images(for: ids)
    }

    @MainActor static func captureSelected(id: CGWindowID) async -> NSImage? {
        guard !Task.isCancelled, id < 0xF0000000, shared.allowed(), #available(macOS 14, *) else { return nil }
        let cache = shared
        let generation = cache.gate.generation
        // The await lets a revocation or a new session in, so the gate is checked again after it.
        guard await cache.validate(id, generation: generation) else { return nil }
        let content: SCShareableContent?
        if let recent = cache.recentContent, ProcessInfo.processInfo.systemUptime - cache.contentTime < 2,
           recent.windows.contains(where: { $0.windowID == id }) {
            content = recent
        } else {
            do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
            catch { cache.noteCaptureError(error, generation: generation); return nil }
        }
        guard !Task.isCancelled, cache.gate.generation == generation, cache.allowed(),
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
        catch { cache.noteCaptureError(error, generation: generation); return nil }
        guard !Task.isCancelled, generation == cache.gate.generation,
              let cgImage = await trimmed(raw) else { return nil }
        // The single large overlay must not displace thumbnails or accumulate per window.
        guard await cache.validate(id, generation: generation) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
    /// Crops transparent margins (SCK sometimes returns the window in one corner of a larger
    /// canvas, e.g. on mixed-scale displays). Returns nil for a fully transparent image.
    // Use the generic executor while preserving the caller's cancellation.
    nonisolated private static func trimmed(_ image: CGImage) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        // Opaque formats have no transparent margins. Avoid a full-size scratch bitmap.
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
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
            guard let bounds = PreviewAlphaBounds.find(in: UnsafeRawBufferPointer(buffer),
                                                       width: width, height: height) else { return nil }
            return CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height)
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
                                           generation: Int, update: (CGWindowID, NSImage, Int) -> Void) async {
        guard !Task.isCancelled, generation == cache.gate.generation, cache.allowed() else { return }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            // The permission check can lag behind a revocation; the capture API itself reports it.
            cache.noteCaptureError(error, generation: generation)
            return
        }
        guard !Task.isCancelled, cache.gate.generation == generation, cache.allowed() else { return }
        cache.recentContent = content
        cache.contentTime = ProcessInfo.processInfo.systemUptime
        let wanted = await capturable(ids)
        guard !Task.isCancelled, generation == cache.gate.generation, cache.allowed() else { return }
        cache.block(ids.subtracting(wanted))
        for window in content.windows where wanted.contains(window.windowID) && !cache.gate.isBlocked(window.windowID) {
            guard !Task.isCancelled, generation == cache.gate.generation, cache.allowed() else { return }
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
            catch { cache.noteCaptureError(error, generation: generation); continue }
            guard !Task.isCancelled, generation == cache.gate.generation, cache.allowed() else { return }
            // A cropped CGImage can still reference the complete original buffer.
            guard let bytes = Gate.bitmapBytes(bytesPerRow: raw.bytesPerRow, height: raw.height),
                  let cgImage = await trimmed(raw) else { continue }
            guard await cache.validate(window.windowID, generation: generation) else { continue }
            update(window.windowID, NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)), bytes)
        }
    }

    /// Leaves out windows that opted out of screen capture (sharingType = .none).
    // Off the main actor, and only for the wanted windows: listing every window can take tens of milliseconds.
    nonisolated private static func capturable(_ ids: Set<CGWindowID>) async -> Set<CGWindowID> {
        // This API takes the window ids themselves as array values, not CFNumbers.
        var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let array = CFArrayCreate(nil, &values, values.count, nil)
        let rows = array.flatMap { CGWindowListCreateDescriptionFromArray($0) as? [[String: Any]] } ?? []
        var states: [CGWindowID: Int] = [:]
        for row in rows {
            guard let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let state = (row[kCGWindowSharingState as String] as? NSNumber)?.intValue else { continue }
            states[id] = state
        }
        return PreviewPolicy.capturable(ids, sharingStates: states)
    }

    /// The permission check can lag behind a revocation; the capture API itself reports it.
    private func noteCaptureError(_ error: Error, generation: Int) {
        guard !Task.isCancelled, generation == gate.generation else { return }
        if #available(macOS 12.3, *), (error as NSError).code == SCStreamError.userDeclined.rawValue { revoke() }
    }

    /// Invalidate in-flight writes and release both images and the window catalogue.
    func endSession() {
        Self.sessions.remove(self)
        permissionTimer?.invalidate()
        permissionTimer = nil
        denied = false
        gate.purge()
    }

    private func stopCapture() {
        captureTask?.cancel()
        captureTask = nil
    }
}
