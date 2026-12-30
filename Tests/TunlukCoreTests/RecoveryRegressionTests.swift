import XCTest
@testable import TunlukCore

private final class RecoveryStore: SystemSettingStore {
    var value: SettingValue?
    var saved: SettingRecord?
    var writes = 0

    init(_ record: SettingRecord, _ current: SettingValue?) {
        saved = record
        value = current
    }

    func read(_ id: SystemSettingID) -> SettingValue? { value }
    func record(_ id: SystemSettingID) -> SettingRecord? { saved }
    func setRecord(_ id: SystemSettingID, _ record: SettingRecord?) { saved = record }
    func write(_ id: SystemSettingID, _ newValue: SettingValue?) throws {
        writes += 1
        value = newValue
    }
}

final class RecoveryRegressionTests: XCTestCase {
    private let radius = SystemSettingID.cornerRadius

    private func failedChange(current: Double) -> SettingRecord {
        let previous = SettingRecord(original: .number(8), written: .number(20))
        let attempt = SettingRecord.next(existing: previous, before: .number(20), written: .number(25))
        return SettingRecord.afterFailedWrite(previous: previous, attempted: attempt, current: .number(current))
    }

    func testFailedChangeThatTookEffectRequiresConsentAndRetainsOriginal() {
        let pending = failedChange(current: 25)
        let store = RecoveryStore(pending, .number(25))
        XCTAssertFalse(pending.verified)
        XCTAssertEqual(SystemSettingRestore.restore(radius, store: store), .leftUnverifiable)
        XCTAssertEqual(store.saved, pending)
        XCTAssertEqual(store.writes, 0)
        XCTAssertEqual(SystemSettingRestore.restore(radius, store: store) { review in
            review.current == .number(25) && review.target == .number(8)
        }, .restoredLegacy)
        XCTAssertEqual(store.writes, 1)
        XCTAssertEqual(store.value, .number(8))
        XCTAssertNil(store.saved)
    }

    func testAmbiguousFailureDoesNotAuthorizeEarlierOrForeignValues() {
        let pending = failedChange(current: 22)
        for n in [20.0, 22] {
            let store = RecoveryStore(pending, .number(n))
            XCTAssertNil(SystemSettingRestore.candidate(radius, store: store))
            XCTAssertEqual(SystemSettingRestore.restore(radius, store: store) { _ in true }, .leftUserChanged)
            XCTAssertEqual(store.value, .number(n))
            XCTAssertEqual(store.writes, 0)
        }
    }

    func testRepeatedFailuresNeverAccumulateGuessesOrOverwriteForeignValue() {
        var pending = failedChange(current: 22)
        for n in [30.0, 31, 32, 33, 34, 30, 35] {
            let attempt = SettingRecord.next(existing: pending, before: .number(20), written: .number(n))
            pending = SettingRecord.afterFailedWrite(previous: pending, attempted: attempt, current: .number(20))
            XCTAssertFalse(pending.verified)
            XCTAssertTrue(pending.acceptedWritten.isEmpty)
            XCTAssertEqual(pending.original, .number(20))
            XCTAssertEqual(pending.written, .number(n))
        }
        let store = RecoveryStore(pending, .number(99))
        XCTAssertEqual(SystemSettingRestore.restore(radius, store: store), .leftUserChanged)
        XCTAssertEqual(store.value, .number(99))
        XCTAssertEqual(store.writes, 0)
    }

    func testLegacyGuessListIsBoundedAndSuccessfulWriteStartsFresh() {
        let old = SettingRecord(originalText: "n:8", writtenText: "n:25",
                                acceptedWrittenText: "n:1,n:2,n:3,n:4,n:5,n:6", verified: true)
        XCTAssertEqual(old.acceptedWritten.count, SettingRecord.maxAccepted)
        XCTAssertFalse(old.verified)
        let next = SettingRecord.next(existing: old, before: .number(25), written: .number(12))
        XCTAssertEqual(next, SettingRecord(original: .number(25), written: .number(12)))
        XCTAssertNil(next.acceptedWrittenText)
        let store = RecoveryStore(next, .number(12))
        XCTAssertEqual(SystemSettingRestore.restore(radius, store: store), .restored)
        XCTAssertEqual(store.value, .number(25))
    }

    func testFailedWriteAfterLegacyRecordCannotRestoreStaleOriginal() {
        let legacy = SettingRecord(originalText: "n:8", writtenText: nil)
        let attempt = SettingRecord.next(existing: legacy, before: .number(13), written: .number(21))
        let pending = SettingRecord.afterFailedWrite(previous: legacy, attempted: attempt, current: nil)
        let store = RecoveryStore(pending, .number(21))
        XCTAssertEqual(SystemSettingRestore.restore(radius, store: store), .leftUnverifiable)
        XCTAssertEqual(store.writes, 0)
        XCTAssertEqual(SystemSettingRestore.restore(radius, store: store) { _ in true }, .restoredLegacy)
        XCTAssertEqual(store.value, .number(13))
    }

    func testFailedFirstWriteWithUnchangedSettingClearsPendingWithoutWriting() {
        let attempt = SettingRecord.next(existing: nil, before: .bool(false), written: .bool(true))
        let pending = SettingRecord.afterFailedWrite(previous: nil, attempted: attempt, current: .bool(false))
        XCTAssertFalse(pending.verified)
        let store = RecoveryStore(pending, .bool(false))
        XCTAssertEqual(SystemSettingRestore.restore(.tiledMargins, store: store), .alreadyOriginal)
        XCTAssertEqual(store.writes, 0)
        XCTAssertNil(store.saved)
    }

    func testReplacingRecordDuringConsentPreservesNewRecordAndCancelsWrite() {
        let store = RecoveryStore(failedChange(current: 25), .number(25))
        let replacement = SettingRecord(original: .number(12), written: .number(25))
        XCTAssertEqual(SystemSettingRestore.restore(radius, store: store) { _ in
            store.saved = replacement
            return true
        }, .leftUserChanged)
        XCTAssertEqual(store.saved, replacement)
        XCTAssertEqual(store.value, .number(25))
        XCTAssertEqual(store.writes, 0)
    }
}
