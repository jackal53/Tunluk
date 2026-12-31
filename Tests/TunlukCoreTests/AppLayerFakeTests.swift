import XCTest
@testable import TunlukCore

final class AppLayerFakeTests: XCTestCase {
    private final class Writer: WindowWriting {
        var positionOK = true
        var sizeOK = true
        var positions: [CGPoint] = []
        var sizes: [CGSize] = []
        func setPosition(_ position: CGPoint) -> Bool {
            positions.append(position)
            return positionOK
        }
        func setSize(_ size: CGSize) -> Bool {
            sizes.append(size)
            return sizeOK
        }
    }

    private struct Neighbor: LinkedNeighbor {
        let window = Writer()
        var last = CGRect(x: 0, y: 0, width: 100, height: 100)
        let pid: Int32 = 1
        var loss: NeighborLoss?
    }
    private let frame = CGRect(x: 12, y: 30, width: 130, height: 140)

    func testResizeSuccess() {
        let n = Neighbor()
        XCTAssertEqual(LinkedResizeStep.apply([n]) { _ in frame }[0].last, frame)
        XCTAssertEqual(n.window.positions, [frame.origin])
        XCTAssertEqual(n.window.sizes, [frame.size])
    }

    func testPositionFailure() {
        let n = Neighbor()
        n.window.positionOK = false
        let updated = LinkedResizeStep.apply([n]) { _ in frame }
        XCTAssertEqual(updated[0].last, CGRect(origin: n.last.origin, size: frame.size))
    }

    func testSizeFailure() {
        let n = Neighbor()
        n.window.sizeOK = false
        let updated = LinkedResizeStep.apply([n]) { _ in frame }
        XCTAssertEqual(updated[0].last, CGRect(origin: frame.origin, size: n.last.size))
        n.window.sizeOK = true
        XCTAssertEqual(LinkedResizeStep.apply(updated) { _ in frame }[0].last, frame)
        XCTAssertEqual(n.window.positions.count, 1)
    }

    func testResizeAndRestoreRetry() {
        let n = Neighbor()
        n.window.positionOK = false
        n.window.sizeOK = false
        let pending = LinkedResizeStep.apply([n]) { _ in frame }
        XCTAssertEqual(pending[0].last, n.last)
        XCTAssertEqual(DeferredRestore.action(leftButtonDown: true, hasPendingRecord: true,
                                              recordAlreadyStored: false), .putRecordBack)
        n.window.positionOK = true
        n.window.sizeOK = true
        XCTAssertEqual(LinkedResizeStep.apply(pending) { _ in frame }[0].last, frame)
        XCTAssertEqual(n.window.positions.count, 2)
        XCTAssertEqual(n.window.sizes.count, 2)
        XCTAssertEqual(DeferredRestore.action(leftButtonDown: false, hasPendingRecord: true,
                                              recordAlreadyStored: true), .apply)
    }

    func testUnchangedSkipped() {
        let n = Neighbor()
        XCTAssertEqual(LinkedResizeStep.apply([n]) { $0.last }[0].last, n.last)
        XCTAssertTrue(n.window.positions.isEmpty)
        XCTAssertTrue(n.window.sizes.isEmpty)
    }

    private final class Runner: ProcessRunning {
        let outcomes: [ProcessResult] = [.timedOut, .exited(1), .failedToStart, .exited(0)]
        var calls: [[String]] = []
        func run(executable: String, arguments: [String], timeout: TimeInterval) -> ProcessResult {
            XCTAssertEqual(executable, "/usr/bin/tccutil")
            XCTAssertEqual(timeout, 3)
            calls.append(arguments)
            return outcomes[(calls.count - 1) % outcomes.count]
        }
    }

    private final class Trash: TrashMoving {
        var finish: ((Error?) -> Void)?
        func moveToTrash(completion: @escaping (Error?) -> Void) { finish = completion }
    }

    func testResetFailuresAndReentry() {
        let flow = UninstallFlow()
        let runner = Runner()
        let trash = Trash()
        var cleaned = false
        var completed = false
        XCTAssertTrue(flow.run(bundleIDs: ["example"], runner: runner, trash: trash, cleanup: { cleaned = true }) {
            XCTAssertEqual($0.resets, runner.outcomes)
            XCTAssertEqual($0.failedServices, [.accessibility, .screenCapture, .listenEvent])
            XCTAssertNil($0.trashError)
            XCTAssertTrue($0.cleanupRequested)
            completed = true
        })
        XCTAssertFalse(flow.run(bundleIDs: ["example"], runner: runner, trash: trash, cleanup: {}) { _ in })
        XCTAssertEqual(runner.calls, ["Accessibility", "ScreenCapture", "ListenEvent", "PostEvent"].map {
            ["reset", $0, "example"]
        })
        XCTAssertFalse(cleaned)
        XCTAssertFalse(completed)
        trash.finish?(nil)
        XCTAssertTrue(cleaned)
        XCTAssertTrue(completed)
    }

    func testCancelledPreparationHasNoRemovalSideEffectsAndAllowsRetry() {
        let flow = UninstallFlow(), runner = Runner(), trash = Trash()
        XCTAssertFalse(flow.run(bundleIDs: ["example"], runner: runner, trash: trash,
                                prepare: { false }, cleanup: { XCTFail("unexpected cleanup") }) { _ in
            XCTFail("unexpected completion")
        })
        XCTAssertTrue(runner.calls.isEmpty)
        XCTAssertNil(trash.finish)
        XCTAssertTrue(flow.run(bundleIDs: ["example"], runner: runner, trash: trash,
                               prepare: { true }, cleanup: {}) { _ in })
        XCTAssertEqual(runner.calls.count, 4)
        trash.finish?(nil)
    }

    func testCleanupRunsOnlyOnceAfterTrashSuccess() {
        let trash = Trash()
        var events: [String] = []
        UninstallFlow().run(bundleIDs: ["example"], runner: Runner(), trash: trash,
                            cleanup: { events.append("cleanup") }) { _ in events.append("completed") }
        XCTAssertTrue(events.isEmpty)
        trash.finish?(nil)
        trash.finish?(nil)
        XCTAssertEqual(events, ["cleanup", "completed"])
    }

    func testTrashFailure() {
        let flow = UninstallFlow()
        let trash = Trash()
        var completed = false
        var cleaned = false
        XCTAssertTrue(flow.run(bundleIDs: ["example"], runner: Runner(), trash: trash, cleanup: { cleaned = true }) {
            XCTAssertNotNil($0.trashError)
            XCTAssertFalse($0.cleanupRequested)
            completed = true
        })
        trash.finish?(NSError(domain: "test", code: 1))
        XCTAssertTrue(completed)
        XCTAssertFalse(cleaned)
        // The flow is free again after a failure.
        XCTAssertTrue(flow.run(bundleIDs: ["example"], runner: Runner(), trash: Trash(), cleanup: {}) { _ in })
    }

    private final class Permission: PermissionProviding {
        var screenCaptureGranted = true
    }

    func testRevocationPurges() {
        let permission = Permission()
        let gate = PreviewGate<Int, String>(permission: permission)
        XCTAssertTrue(gate.store("one", for: 1, generation: gate.generation))
        XCTAssertTrue(gate.store("two", for: 2, generation: gate.generation))
        XCTAssertEqual(gate.image(for: 1), "one")
        permission.screenCaptureGranted = false
        XCTAssertNil(gate.image(for: 1))
        permission.screenCaptureGranted = true
        XCTAssertNil(gate.image(for: 2))
    }

    func testRevokedCaptureAndRecovery() {
        let permission = Permission()
        let gate = PreviewGate<Int, String>(permission: permission)
        let token = gate.generation
        permission.screenCaptureGranted = false
        XCTAssertFalse(gate.store("old", for: 1, generation: token))
        permission.screenCaptureGranted = true
        XCTAssertNil(gate.image(for: 1))
        XCTAssertFalse(gate.store("late", for: 1, generation: token))
        XCTAssertTrue(gate.store("new", for: 1, generation: gate.generation))
        XCTAssertEqual(gate.image(for: 1), "new")
    }

    func testCancelledCapture() {
        let gate = PreviewGate<Int, String>(permission: Permission())
        let token = gate.generation
        gate.cancel()
        XCTAssertFalse(gate.store("late", for: 1, generation: token))
        XCTAssertNil(gate.image(for: 1))
    }

    func testHelpersRunOffMainAndCompletionComesBackOnMain() {
        final class ThreadRunner: ProcessRunning {
            var onMain: [Bool] = []
            func run(executable: String, arguments: [String], timeout: TimeInterval) -> ProcessResult {
                onMain.append(Thread.isMainThread); return .exited(0)
            }
        }
        final class MainTrash: TrashMoving {
            var onMain = false
            func moveToTrash(completion: @escaping (Error?) -> Void) { onMain = Thread.isMainThread; completion(nil) }
        }
        let flow = UninstallFlow()
        let runner = ThreadRunner(), trash = MainTrash()
        var done = false
        XCTAssertTrue(flow.run(bundleIDs: ["example"], runner: runner, trash: trash,
                               worker: DispatchQueue(label: "test.uninstall"), cleanup: {}) { _ in done = true })
        let limit = Date().addingTimeInterval(5)
        while !done && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(done)
        XCTAssertEqual(runner.onMain.count, 4)
        XCTAssertFalse(runner.onMain.contains(true))
        XCTAssertTrue(trash.onMain)
    }
}
