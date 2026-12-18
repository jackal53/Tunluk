import XCTest
@testable import TunlukCore

/// One test per defect fixed after the independent audit.
final class FixRegressionTests: XCTestCase {
    func testFailedSizeWriteKeepsOldSizeOnRecord() {
        let last = CGRect(x: 0, y: 0, width: 400, height: 300)
        let target = CGRect(x: 50, y: 0, width: 500, height: 300)
        let r = LinkWrite.updated(last: last, target: target, positioned: true, sized: false)
        XCTAssertEqual(r.origin, target.origin)
        XCTAssertEqual(r.size, last.size)
    }

    func testFailedPositionWriteKeepsOldOriginOnRecord() {
        let last = CGRect(x: 0, y: 0, width: 400, height: 300)
        let target = CGRect(x: 50, y: 0, width: 500, height: 300)
        let r = LinkWrite.updated(last: last, target: target, positioned: false, sized: true)
        XCTAssertEqual(r.origin, last.origin)
        XCTAssertEqual(r.size, target.size)
    }

    func testSuccessfulWritesRecordTheTarget() {
        let last = CGRect(x: 0, y: 0, width: 400, height: 300)
        let target = CGRect(x: 50, y: 10, width: 500, height: 320)
        XCTAssertEqual(LinkWrite.updated(last: last, target: target, positioned: true, sized: true), target)
    }

    func testSameSizeDifferentPositionIsNotTheSameWindow() {
        let wanted = CGRect(x: 1000, y: 100, width: 800, height: 600)
        let other = CGRect(x: 1080, y: 100, width: 800, height: 600)
        XCTAssertFalse(Geometry.isNear(other, wanted, tolerance: 2))
        XCTAssertTrue(Geometry.isNear(wanted.offsetBy(dx: 1, dy: -1), wanted, tolerance: 2))
    }

    func testDeferredRestoreAppliesWhenNothingElseHappened() {
        XCTAssertEqual(DeferredRestore.action(leftButtonDown: false, hasPendingRecord: true, recordAlreadyStored: false), .apply)
    }

    func testDeferredRestoreKeepsOriginalSizeWhenWindowIsGrabbedAgain() {
        XCTAssertEqual(DeferredRestore.action(leftButtonDown: true, hasPendingRecord: true, recordAlreadyStored: false), .putRecordBack)
    }

    func testDeferredRestoreDoesNotOverwriteANewerRecord() {
        XCTAssertEqual(DeferredRestore.action(leftButtonDown: true, hasPendingRecord: true, recordAlreadyStored: true), .nothing)
        XCTAssertEqual(DeferredRestore.action(leftButtonDown: true, hasPendingRecord: false, recordAlreadyStored: false), .nothing)
    }

    func testRecordPutBackIntoTheStoreCanBeTakenAgain() {
        var store = RestoreStore()
        let snapped = CGRect(x: 0, y: 0, width: 960, height: 1000)
        let record = SnapRecord(originalFrame: CGRect(x: 100, y: 100, width: 900, height: 700), snappedFrame: snapped,
                                zone: .leftHalf, displayID: 1, ownerPID: 7)
        store.recordSnap(windowID: 42, record)
        let taken = store.takeIfStillSnapped(windowID: 42, currentFrame: snapped, ownerPID: 7)
        XCTAssertNotNil(taken)
        XCTAssertNil(store.record(for: 42))
        store.recordSnap(windowID: 42, taken!)
        XCTAssertNotNil(store.takeIfStillSnapped(windowID: 42, currentFrame: snapped, ownerPID: 7))
    }

    func testCleanupPathsNeverEnterTheCommandText() {
        let nasty = "/tmp/x/Prefs/it's a \"test\"; rm -rf ~.plist"
        let args = UninstallPlan.cleanupArguments(files: [nasty, "/b.plist"])
        XCTAssertEqual(args[0], "-c")
        XCTAssertFalse(args[1].contains("Library"))
        XCTAssertFalse(args[1].contains("rm -rf ~"))
        XCTAssertEqual(Array(args.dropFirst(3)), [nasty, "/b.plist"])
    }

    func testEveryDragMovesTheScrollOnSomeAxis() {
        // A press that counts as a drag must never end up with zero speed (it would lose the click).
        for dx in stride(from: -12, through: 12, by: 1) {
            for dy in stride(from: -12, through: 12, by: 1) {
                let x = CGFloat(dx), y = CGFloat(dy)
                if MiddleScrollLogic.isDrag(dx: x, dy: y) {
                    XCTAssertTrue(MiddleScrollLogic.speed(offset: x) != 0 || MiddleScrollLogic.speed(offset: y) != 0)
                }
            }
        }
    }
}
