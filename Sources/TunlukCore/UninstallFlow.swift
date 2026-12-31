import Foundation

public enum ProcessResult: Equatable {
    case exited(Int32)
    case timedOut
    case failedToStart
}

public protocol ProcessRunning {
    func run(executable: String, arguments: [String], timeout: TimeInterval) -> ProcessResult
}

public protocol TrashMoving {
    /// Checked before anything is changed.
    func canMoveToTrash() -> Bool
    func moveToTrash(completion: @escaping (Error?) -> Void)
}

public extension TrashMoving {
    func canMoveToTrash() -> Bool { true }
}

/// Only conditions that make the move certainly fail. Ownership and write access are not among them:
/// the system may still be able to move such a bundle after asking for authorization.
public struct Trashability {
    public var volumeReadOnly, translocated, locked: Bool
    public init(volumeReadOnly: Bool, translocated: Bool, locked: Bool) {
        self.volumeReadOnly = volumeReadOnly; self.translocated = translocated; self.locked = locked
    }
    /// Reads the facts for one bundle.
    public init(app: URL) {
        let values = try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey, .isUserImmutableKey, .isSystemImmutableKey])
        self.init(volumeReadOnly: values?.volumeIsReadOnly == true,
                  translocated: app.path.contains("/AppTranslocation/"),
                  locked: values?.isUserImmutable == true || values?.isSystemImmutable == true)
    }
    public var movable: Bool { !volumeReadOnly && !translocated && !locked }
}

public enum ResetService: String, CaseIterable {
    case accessibility = "Accessibility"
    case screenCapture = "ScreenCapture"
    case listenEvent = "ListenEvent"
    case postEvent = "PostEvent"
}

public struct UninstallResult {
    public var failedServices: [ResetService] {
        let services = ResetService.allCases
        return services.enumerated().compactMap { index, service in
            resets.indices.contains { $0 % services.count == index && resets[$0] != .exited(0) } ? service : nil
        }
    }
    /// In bundle order, then Accessibility, ScreenCapture, ListenEvent and PostEvent.
    public let resets: [ProcessResult]
    public let trashError: Error?
    public var loginItemError: Error? = nil
    public var cleanupRequested: Bool { trashError == nil }
}

/// Start on the main thread. With a worker queue, only the blocking helpers run off-main.
public final class UninstallFlow {
    private var running = false

    public init() {}

    @discardableResult
    public func run(bundleIDs: [String], runner: ProcessRunning, trash: TrashMoving,
                    worker: DispatchQueue? = nil, prepare: () -> Bool = { true },
                    removeLoginItem: () throws -> Void = {},
                    onBlocked: () -> Void = {},
                    cleanup: @escaping () -> Void,
                    completion: @escaping (UninstallResult) -> Void) -> Bool {
        guard !running else { return false }
        running = true
        guard trash.canMoveToTrash() else { running = false; onBlocked(); return false }
        guard prepare() else { running = false; return false }
        var loginItemError: Error?
        do { try removeLoginItem() } catch { loginItemError = error }
        let reset = {
            bundleIDs.flatMap { id in
                ResetService.allCases.map { service in
                    runner.run(executable: "/usr/bin/tccutil", arguments: ["reset", service.rawValue, id], timeout: 3)
                }
            }
        }
        let move = { (resets: [ProcessResult]) in
            var finished = false
            trash.moveToTrash { error in
                guard !finished else { return }
                finished = true
                let result = UninstallResult(resets: resets, trashError: error, loginItemError: loginItemError)
                if result.cleanupRequested { cleanup() }
                completion(result)
                self.running = false
            }
        }
        if let worker {
            worker.async {
                let results = reset()
                DispatchQueue.main.async { move(results) }
            }
        } else {
            move(reset())
        }
        return true
    }
}
