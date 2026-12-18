public protocol PermissionProviding {
    var screenCaptureGranted: Bool { get }
}

/// Access on the same serial queue as the capture completions.
public final class PreviewGate<Key: Hashable, Image> {
    private let permission: PermissionProviding
    private let onPurge: () -> Void
    private var images: [Key: Image] = [:]
    public private(set) var generation = 0

    public init(permission: PermissionProviding, onPurge: @escaping () -> Void = {}) {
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
        hasAccess() ? images[id] : nil
    }

    public func images(for ids: Set<Key>) -> [Key: Image] {
        hasAccess() ? images.filter { ids.contains($0.key) } : [:]
    }

    public func retainOnly(_ ids: Set<Key>) {
        images = images.filter { ids.contains($0.key) }
    }

    @discardableResult
    public func store(_ image: Image, for id: Key, generation token: Int) -> Bool {
        guard hasAccess(), token == generation else { return false }
        images[id] = image
        return true
    }

    public func cancel() {
        generation &+= 1
    }

    public func purge() {
        cancel()
        images.removeAll()
        onPurge()
    }
}
