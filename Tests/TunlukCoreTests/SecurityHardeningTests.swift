import XCTest
import Foundation
@testable import TunlukCore

private final class Screen: PermissionProviding {
    var screenCaptureGranted = true
}

private final class Runner: ProcessRunning {
    var calls = 0
    func run(executable: String, arguments: [String], timeout: TimeInterval) -> ProcessResult { calls += 1; return .exited(0) }
}

private final class Trash: TrashMoving {
    var movable = true
    var moved = false
    func canMoveToTrash() -> Bool { movable }
    func moveToTrash(completion: @escaping (Error?) -> Void) { moved = true; completion(nil) }
}

private final class Store: SystemSettingStore {
    var values: [SystemSettingID: SettingValue] = [:]
    var records: [SystemSettingID: SettingRecord] = [:]
    func read(_ id: SystemSettingID) -> SettingValue? { values[id] }
    func write(_ id: SystemSettingID, _ value: SettingValue?) throws { values[id] = value }
    func record(_ id: SystemSettingID) -> SettingRecord? { records[id] }
    func setRecord(_ id: SystemSettingID, _ record: SettingRecord?) { records[id] = record }
}

final class SecurityHardeningTests: XCTestCase {
    // MARK: event taps

    func testKeyboardTapExistsOnlyWhenEverythingAsksForIt() {
        XCTAssertTrue(InputTapPolicy.keyboardWanted(enabled: true, setting: true, trusted: true, setupPending: false))
        XCTAssertFalse(InputTapPolicy.keyboardWanted(enabled: true, setting: false, trusted: true, setupPending: false))
        XCTAssertFalse(InputTapPolicy.keyboardWanted(enabled: false, setting: true, trusted: true, setupPending: false))
        XCTAssertFalse(InputTapPolicy.keyboardWanted(enabled: true, setting: true, trusted: false, setupPending: false))
        XCTAssertFalse(InputTapPolicy.keyboardWanted(enabled: true, setting: true, trusted: true, setupPending: true))
    }

    func testAbsentTapStopsRetryingButAFailedOneDoesNot() {
        XCTAssertTrue(InputTapPolicy.ready(wanted: false, installed: false))
        XCTAssertFalse(InputTapPolicy.ready(wanted: true, installed: false))
        XCTAssertTrue(InputTapPolicy.ready(wanted: true, installed: true))
    }

    func testRevokedTrustNeverReenablesATap() {
        XCTAssertFalse(InputTapPolicy.mayReenable(trusted: false))
        XCTAssertTrue(InputTapPolicy.mayReenable(trusted: true))
    }

    // MARK: preview cleanup on Screen Recording revocation

    private func gate(_ p: Screen) -> PreviewGate<Int, String> { PreviewGate(permission: p, byteLimit: 100) }

    func testRevocationEmptiesBothPanels() {
        let p = Screen(), switcher = gate(p), assist = gate(p)
        XCTAssertTrue(switcher.store("a", for: 1, generation: switcher.generation, bytes: 10))
        XCTAssertTrue(assist.store("b", for: 2, generation: assist.generation, bytes: 10))
        p.screenCaptureGranted = false
        XCTAssertNil(switcher.image(for: 1))
        XCTAssertTrue(assist.images(for: [2]).isEmpty)
        XCTAssertEqual(switcher.storedBytes + assist.storedBytes, 0)
    }

    func testInFlightCaptureCannotStoreAfterRevocation() {
        let p = Screen(), g = gate(p)
        let token = g.generation
        p.screenCaptureGranted = false
        XCTAssertFalse(g.store("late", for: 1, generation: token, bytes: 10))
        XCTAssertNotEqual(g.generation, token)
    }

    func testLateResultIsRejectedAfterRegrantInTheSameSession() {
        let p = Screen(), g = gate(p)
        let token = g.generation
        p.screenCaptureGranted = false
        XCTAssertFalse(g.hasAccess())
        p.screenCaptureGranted = true
        XCTAssertFalse(g.store("stale", for: 1, generation: token, bytes: 10))
        XCTAssertNil(g.image(for: 1))
        XCTAssertTrue(g.store("new", for: 1, generation: g.generation, bytes: 10))
    }

    func testRevocationRunsThePurgeHandlerThatHidesTheLargeOverlay() {
        let p = Screen()
        var purged = 0
        let g = PreviewGate<Int, String>(permission: p, onPurge: { purged += 1 })
        let token = g.generation   // the overlay's capture holds this, it never stores into the gate
        p.screenCaptureGranted = false
        XCTAssertFalse(g.hasAccess())
        XCTAssertEqual(purged, 1)
        XCTAssertNotEqual(g.generation, token)
    }

    // MARK: capture opt-out and thumbnail permission

    func testWindowsThatOptedOutAreNotCaptured() {
        XCTAssertEqual(PreviewPolicy.capturable([1, 2, 3], sharingStates: [1: 0, 2: 1, 3: 2]), [2, 3])
    }

    func testMissingAndUnknownSharingStatesFailClosed() {
        XCTAssertTrue(PreviewPolicy.capturable([1, 2, 3], sharingStates: [2: -1, 3: 99]).isEmpty)
    }

    func testSharingChangeClearsThumbnailAndOverlayAndRejectsDelayedWrites() {
        let g = gate(Screen()), token = g.generation
        XCTAssertTrue(g.store("private", for: 1, generation: token, bytes: 10))
        XCTAssertTrue(g.store("public", for: 2, generation: token, bytes: 20))
        var removed = [Int]()
        g.block([1, 3]) { removed.append($0) } // 3 has only a large overlay
        XCTAssertEqual(removed.sorted(), [1, 3])
        XCTAssertEqual(g.cachedIDs, [2])
        XCTAssertEqual(g.storedBytes, 20)
        XCTAssertNil(g.image(for: 1))
        XCTAssertTrue(g.isBlocked(3))
        XCTAssertFalse(g.store("late", for: 1, generation: token, bytes: 10))
        g.cancel()
        XCTAssertFalse(g.store("refresh", for: 1, generation: g.generation, bytes: 10))
        g.purge()
        XCTAssertFalse(g.store("late", for: 1, generation: token, bytes: 10))
        XCTAssertTrue(g.store("fresh", for: 1, generation: g.generation, bytes: 10))
    }

    func testThumbnailPermissionIsOfferedOnlyWhenSomethingShowsThumbnails() {
        func needed(_ on: Bool, _ thumbs: Bool, _ large: Bool, _ assist: Bool) -> Bool {
            PreviewPolicy.thumbnailsNeeded(switcherEnabled: on, switcherShowsThumbnails: thumbs,
                                           previewSelected: large, placementAssist: assist)
        }
        XCTAssertFalse(needed(false, true, true, false))
        XCTAssertFalse(needed(true, false, false, false))
        XCTAssertTrue(needed(true, true, false, false))
        XCTAssertTrue(needed(true, false, true, false))
        XCTAssertTrue(needed(false, false, false, true))
    }

    // MARK: uninstall

    func testUnmovableAppChangesNothing() {
        let flow = UninstallFlow(), runner = Runner(), trash = Trash()
        trash.movable = false
        var prepared = false, loginRemoved = false, cleaned = false, blocked = false
        XCTAssertFalse(flow.run(bundleIDs: ["x"], runner: runner, trash: trash,
                                prepare: { prepared = true; return true },
                                removeLoginItem: { loginRemoved = true },
                                onBlocked: { blocked = true },
                                cleanup: { cleaned = true }, completion: { _ in XCTFail("must not complete") }))
        XCTAssertTrue(blocked)
        XCTAssertFalse(prepared || loginRemoved || cleaned || trash.moved)
        XCTAssertEqual(runner.calls, 0)
    }

    func testLoginItemFailureIsReported() {
        struct Failure: Error {}
        var result: UninstallResult?
        UninstallFlow().run(bundleIDs: ["x"], runner: Runner(), trash: Trash(),
                            removeLoginItem: { throw Failure() }, cleanup: {}, completion: { result = $0 })
        XCTAssertTrue(result?.loginItemError is Failure)
    }

    func testOnlyCertainFailuresBlockTheMove() {
        func movable(_ readOnly: Bool, _ translocated: Bool, _ locked: Bool) -> Bool {
            Trashability(volumeReadOnly: readOnly, translocated: translocated, locked: locked).movable
        }
        XCTAssertTrue(movable(false, false, false))
        XCTAssertFalse(movable(true, false, false))
        XCTAssertFalse(movable(false, true, false))
        XCTAssertFalse(movable(false, false, true))
    }

    func testTrashabilityReadsTheBundle() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = dir.appendingPathComponent("x.app")
        let translocated = dir.appendingPathComponent("AppTranslocation/x.app")
        try files.createDirectory(at: app, withIntermediateDirectories: true)
        try files.createDirectory(at: translocated, withIntermediateDirectories: true)
        defer {
            try? files.setAttributes([.immutable: false], ofItemAtPath: app.path)
            try? files.removeItem(at: dir)
        }
        XCTAssertTrue(Trashability(app: app).movable)
        XCTAssertFalse(Trashability(app: translocated).movable)
        try files.setAttributes([.immutable: true], ofItemAtPath: app.path)
        XCTAssertFalse(Trashability(app: URL(fileURLWithPath: app.path)).movable)
    }

    // MARK: system setting records

    func testReturningToTheOriginalThroughTheWritePathClosesTheRecord() throws {
        let s = Store()
        s.values[.cornerRadius] = .number(8)
        try SystemSettingRestore.write(.cornerRadius, .number(20), store: s)
        XCTAssertEqual(s.records[.cornerRadius]?.original, .number(8))
        try SystemSettingRestore.write(.cornerRadius, .number(8), store: s)
        XCTAssertNil(s.records[.cornerRadius])
        XCTAssertEqual(s.values[.cornerRadius], .number(8))
    }

    func testPendingRecordAfterCrashKeepsTheOriginal() {
        var pending = SettingRecord.next(existing: nil, before: .number(8), written: .number(20))
        pending.verified = false
        let next = SettingRecord.next(existing: pending, before: .number(20), written: .number(24))
        XCTAssertEqual(next.original, .number(8))
        let s = Store()
        s.values[.cornerRadius] = .number(24)
        s.records[.cornerRadius] = next
        XCTAssertEqual(SystemSettingRestore.restore(.cornerRadius, store: s), .restored)
        XCTAssertEqual(s.values[.cornerRadius], .number(8))
    }

    func testPendingRecordThatNeverLandedStartsFromTheCurrentValue() {
        var pending = SettingRecord.next(existing: nil, before: .number(8), written: .number(20))
        pending.verified = false
        XCTAssertEqual(SettingRecord.next(existing: pending, before: .number(12), written: .number(24)).original, .number(12))
    }

    func testUnknownOriginalStaysUnknown() {
        let legacy = SettingRecord(originalText: nil, writtenText: nil)
        let next = SettingRecord.next(existing: legacy, before: .number(20), written: .number(24))
        XCTAssertFalse(next.originalKnown)
        let again = SettingRecord.next(existing: next, before: .number(24), written: .number(12))
        XCTAssertFalse(again.originalKnown)
        let s = Store()
        s.values[.cornerRadius] = .number(12)
        s.records[.cornerRadius] = again
        XCTAssertEqual(SystemSettingRestore.restore(.cornerRadius, store: s), .leftUnverifiable)
        XCTAssertEqual(s.values[.cornerRadius], .number(12))
    }

    func testUnexpectedStoredTypeIsNotTreatedAsAbsent() {
        XCTAssertNil(SystemSettingID.cornerRadius.parse("20"))
        XCTAssertNil(SystemSettingID.tiledMargins.parse("false"))
        XCTAssertEqual(SystemSettingID.cornerRadius.parse(nil), .some(nil))
        XCTAssertEqual(SystemSettingID.cornerRadius.parse(NSNumber(value: 20)), .some(.number(20)))
        XCTAssertEqual(SystemSettingID.tiledMargins.parse(NSNumber(value: false)), .some(.bool(false)))
    }
}
