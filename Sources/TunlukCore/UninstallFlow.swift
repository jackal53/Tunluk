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
    func moveToTrash(completion: @escaping (Error?) -> Void)
}

public struct UninstallResult {
    /// In bundle order, then Accessibility, ScreenCapture, ListenEvent and PostEvent.
    public let resets: [ProcessResult]
    public let trashError: Error?
    public var cleanupRequested: Bool { trashError == nil }
}

/// Start on the main thread. With a worker queue, only the blocking helpers run off-main.
public final class UninstallFlow {
    private var running = false

    public init() {}

    @discardableResult
    public func run(bundleIDs: [String], runner: ProcessRunning, trash: TrashMoving,
                    worker: DispatchQueue? = nil, prepare: () -> Void = {},
                    cleanup: @escaping () -> Void,
                    completion: @escaping (UninstallResult) -> Void) -> Bool {
        guard !running else { return false }
        running = true
        prepare()
        let reset = {
            bundleIDs.flatMap { id in
                ["Accessibility", "ScreenCapture", "ListenEvent", "PostEvent"].map { service in
                    runner.run(executable: "/usr/bin/tccutil", arguments: ["reset", service, id], timeout: 3)
                }
            }
        }
        let move = { (resets: [ProcessResult]) in
            trash.moveToTrash { error in
                let result = UninstallResult(resets: resets, trashError: error)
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
