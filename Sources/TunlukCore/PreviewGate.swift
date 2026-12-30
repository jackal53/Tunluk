public protocol PermissionProviding {
    var screenCaptureGranted: Bool { get }
}

/// Access on the same serial queue as the capture completions.
public final class PreviewGate<Key: Hashable, Image> {
    private let permission: PermissionProviding
    private let onPurge: () -> Void
    private let byteLimit: Int?
    private var images: [Key: (image: Image, bytes: Int)] = [:]
    private var insertionOrder: [Key] = []
    public private(set) var storedBytes = 0
    public private(set) var generation = 0

    public init(permission: PermissionProviding, byteLimit: Int? = nil, onPurge: @escaping () -> Void = {}) {
        self.byteLimit = byteLimit
        self.permission = permission
        self.onPurge = onPurge
    }

    public func hasAccess() -> Bool {
        guard permission.screenCaptureGranted else {
            purge()
            return false
        }
        return true
    }

    public func image(for id: Key) -> Image? {
        hasAccess() ? images[id]?.image : nil
    }

    public func images(for ids: Set<Key>) -> [Key: Image] {
        hasAccess() ? images.filter { ids.contains($0.key) }.mapValues { $0.image } : [:]
    }

    public func retainOnly(_ ids: Set<Key>, onEvict: (Key) -> Void = { _ in }) {
        let removed = insertionOrder.filter { !ids.contains($0) }
        insertionOrder.removeAll { !ids.contains($0) }
        for key in removed { removeImage(key) }
        removed.forEach(onEvict)
    }

    private func removeImage(_ key: Key) {
        if let entry = images.removeValue(forKey: key) { storedBytes -= entry.bytes }
    }

    /// Count the entire backing bitmap, including row padding and cropped margins.
    public static func bitmapBytes(bytesPerRow: Int, height: Int) -> Int? {
        guard bytesPerRow > 0, height > 0 else { return nil }
        let (bytes, overflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        return overflow ? nil : bytes
    }

    @discardableResult
    public func store(_ image: Image, for id: Key, generation token: Int,
                      bytes: Int? = nil, onEvict: (Key) -> Void = { _ in }) -> Bool {
        guard token == generation, hasAccess() else { return false }
        let cost = bytes ?? 0
        let limit = byteLimit ?? Int.max
        guard (byteLimit == nil || cost > 0), cost >= 0, cost <= limit else { return false }
        if images[id] != nil {
            removeImage(id)
            insertionOrder.removeAll { $0 == id }
        }
        // Evict oldest captures first. Subtract before adding to avoid integer overflow.
        var evicted: [Key] = []
        while storedBytes > limit - cost {
            let oldest = insertionOrder.removeFirst()
            removeImage(oldest)
            evicted.append(oldest)
        }
        images[id] = (image, cost)
        insertionOrder.append(id)
        storedBytes += cost
        evicted.forEach(onEvict)
        return true
    }

    public func cancel() {
        generation &+= 1
    }

    public func purge() {
        cancel()
        images.removeAll()
        insertionOrder.removeAll()
        storedBytes = 0
        onPurge()
    }
}

/// Bounds of visible pixels in tightly packed, top-down RGBA8 data.
public struct PreviewAlphaBounds: Equatable {
    public let x, y, width, height: Int

    public static func find(in rgba: UnsafeRawBufferPointer, width: Int, height: Int) -> Self? {
        guard width > 0, height > 0, width <= rgba.count / 4 / height else { return nil }
        let stride = width * 4
        var left = width, right = -1, top = height, bottom = -1
        // Search inward from both edges. The interior of the box cannot change
        // the result. Full-width opaque windows need only two probes per row.
        for y in 0..<height {
            if y % 32 == 0 && Task.isCancelled { return nil }
            let row = y * stride + 3
            var first = 0
            while first < width && rgba[row + 4 * first] <= 8 { first += 1 }
            if first == width { continue }
            top = min(top, y)
            bottom = y
            left = min(left, first)
            var last = width - 1
            while last > first && last > right && rgba[row + 4 * last] <= 8 { last -= 1 }
            right = max(last, right)
        }
        guard bottom >= 0 else { return nil }
        return Self(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }
}
