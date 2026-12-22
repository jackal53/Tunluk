import XCTest
import Foundation
@testable import TunlukCore

private final class FakeSettingStore: SystemSettingStore {
    var values: [SystemSettingID: SettingValue] = [:]
    var records: [SystemSettingID: SettingRecord] = [:]
    var failWrites = false
    struct WriteError: Error {}
    func read(_ id: SystemSettingID) -> SettingValue? { values[id] }
    func write(_ id: SystemSettingID, _ value: SettingValue?) throws {
        if failWrites { throw WriteError() }
        values[id] = value
    }
    func record(_ id: SystemSettingID) -> SettingRecord? { records[id] }
    func setRecord(_ id: SystemSettingID, _ record: SettingRecord?) { records[id] = record }
}

final class SystemSettingRestoreTests: XCTestCase {
    private let id = SystemSettingID.tiledMargins
    private let rid = SystemSettingID.cornerRadius

    func testNothingWrittenIsNotTouched() {
        let s = FakeSettingStore(); s.values[id] = .bool(false)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .notTouchedByTunluk)
        XCTAssertEqual(s.values[id], .bool(false))
    }

    func testMarginsAbsentOriginalTunlukWroteFalseWritesTrueNotDelete() {
        let s = FakeSettingStore(); s.values[id] = .bool(false)
        s.records[id] = SettingRecord(original: nil, written: .bool(false))
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .restored)
        XCTAssertEqual(s.values[id], .bool(true)); XCTAssertNil(s.records[id])
    }

    func testMarginsAbsentOriginalCurrentTrueNothingToWrite() {
        let s = FakeSettingStore(); s.values[id] = .bool(true); s.failWrites = true
        s.records[id] = SettingRecord(original: nil, written: .bool(true))
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .alreadyOriginal)
        XCTAssertEqual(s.values[id], .bool(true)); XCTAssertNil(s.records[id])
    }

    func testMarginsAbsentOriginalKeyDeletedByTunlukWritesTrue() {
        let s = FakeSettingStore()   // Tunluk removed the key (written nil): still Tunluk's state
        s.records[id] = SettingRecord(original: nil, written: nil)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .restored)
        XCTAssertEqual(s.values[id], .bool(true))
    }

    func testMarginsAbsentOriginalKeyDeletedLaterWritesTrue() {
        let s = FakeSettingStore()   // Tunluk wrote false, then the key vanished: absent = margins off, so write true
        s.records[id] = SettingRecord(original: nil, written: .bool(false))
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .restored)
        XCTAssertEqual(s.values[id], .bool(true)); XCTAssertNil(s.records[id])
    }

    func testMarginsExplicitFalseOriginalKeyDeletedLaterIsLeftAlone() {
        let s = FakeSettingStore()   // original false, Tunluk wrote true, key now absent: already margins-off, not ours
        s.records[id] = SettingRecord(original: .bool(false), written: .bool(true))
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .leftUserChanged)
        XCTAssertNil(s.values[id])
    }

    func testMarginsManualCommandForAbsentOriginalIsBoolTrue() {
        let s = FakeSettingStore(); s.values[id] = .bool(false); s.failWrites = true
        s.records[id] = SettingRecord(original: nil, written: .bool(false))
        guard case .failed(_, let cmd) = SystemSettingRestore.restore(id, store: s) else { return XCTFail("expected failure") }
        XCTAssertEqual(cmd, "defaults write com.apple.WindowManager EnableTiledWindowMargins -bool true")
    }

    func testRadiusAbsentOriginalStillDeletesKey() {
        let s = FakeSettingStore(); s.values[rid] = .number(20)
        s.records[rid] = SettingRecord(original: nil, written: .number(20))
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .restored)
        XCTAssertNil(s.values[rid]); XCTAssertNil(s.records[rid])
    }

    func testExplicitlyOnBeforeIsRestoredToOn() {
        let s = FakeSettingStore(); s.values[id] = .bool(false)
        s.records[id] = SettingRecord(original: .bool(true), written: .bool(false))
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .restored)
        XCTAssertEqual(s.values[id], .bool(true)); XCTAssertNil(s.records[id])
    }

    func testExplicitlyOffBeforeIsRestoredToOff() {
        let s = FakeSettingStore(); s.values[id] = .bool(true)
        s.records[id] = SettingRecord(original: .bool(false), written: .bool(true))
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .restored)
        XCTAssertEqual(s.values[id], .bool(false))
    }

    func testAlreadyOriginalWritesNothing() {
        let s = FakeSettingStore(); s.values[id] = .bool(false); s.failWrites = true
        s.records[id] = SettingRecord(original: .bool(false), written: .bool(true))
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .alreadyOriginal)
        XCTAssertNil(s.records[id])
    }

    func testRadiusPriorUserValueRestoredNotDeleted() {
        let s = FakeSettingStore(); s.values[rid] = .number(20)
        s.records[rid] = SettingRecord(original: .number(8), written: .number(20))
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .restored)
        XCTAssertEqual(s.values[rid], .number(8))
    }

    func testUserChangedAfterTunlukWroteIsNotTouchedAndRecordCleared() {
        let s = FakeSettingStore(); s.values[id] = .bool(false)
        s.records[id] = SettingRecord(original: nil, written: .bool(true))
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .leftUserChanged)
        XCTAssertEqual(s.values[id], .bool(false)); XCTAssertNil(s.records[id])
    }

    func testNilWriteRecordRequiresAbsentCurrent() {
        let s = FakeSettingStore(); s.values[rid] = .number(15)   // user set a value after Tunluk removed the key
        s.records[rid] = SettingRecord(original: .number(8), written: nil)
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .leftUserChanged)
        XCTAssertEqual(s.values[rid], .number(15))
        s.values[rid] = nil
        s.records[rid] = SettingRecord(original: .number(8), written: nil)
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .restored)
        XCTAssertEqual(s.values[rid], .number(8))
    }

    // MARK: legacy 0.7.x records

    func testLegacyMarginsRestoresKnownOriginalWhenDifferent() {
        let s = FakeSettingStore(); s.values[id] = .bool(false)
        s.records[id] = SettingRecord(originalText: "on", writtenText: nil)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .restoredLegacy)
        XCTAssertEqual(s.values[id], .bool(true)); XCTAssertNil(s.records[id])
    }

    func testLegacyMarginsAbsentOriginalWritesTrue() {
        let s = FakeSettingStore(); s.values[id] = .bool(false)
        s.records[id] = SettingRecord(originalText: "absent", writtenText: nil)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .restoredLegacy)
        XCTAssertEqual(s.values[id], .bool(true))
        s.values[id] = nil   // legacy is permissive: even a missing key gets the explicit true
        s.records[id] = SettingRecord(originalText: "absent", writtenText: nil)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .restoredLegacy)
        XCTAssertEqual(s.values[id], .bool(true))
    }

    func testLegacyMarginsAlreadyOriginalAndUnknownOriginal() {
        let s = FakeSettingStore(); s.values[id] = .bool(true)
        s.records[id] = SettingRecord(originalText: "on", writtenText: nil)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .alreadyOriginal)
        s.records[id] = SettingRecord(originalText: nil, writtenText: nil)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .leftUnverifiable)
        XCTAssertEqual(s.values[id], .bool(true))
    }

    func testLegacyRadiusDeletesKeyIfPresent() {
        let s = FakeSettingStore(); s.values[rid] = .number(12)
        s.records[rid] = SettingRecord(originalText: nil, writtenText: nil)
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .restoredLegacy)
        XCTAssertNil(s.values[rid]); XCTAssertNil(s.records[rid])
        s.records[rid] = SettingRecord(originalText: nil, writtenText: nil)
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .alreadyOriginal)
    }

    // MARK: failures

    func testWriteFailureKeepsRecordAndGivesManualCommand() {
        let s = FakeSettingStore(); s.values[id] = .bool(true); s.failWrites = true
        let record = SettingRecord(original: .bool(false), written: .bool(true))
        s.records[id] = record
        guard case .failed(_, let cmd) = SystemSettingRestore.restore(id, store: s) else { return XCTFail("expected failure") }
        XCTAssertEqual(cmd, "defaults write com.apple.WindowManager EnableTiledWindowMargins -bool false")
        XCTAssertEqual(s.records[id], record)
        XCTAssertEqual(s.values[id], .bool(true))
        s.failWrites = false
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .restored)
    }

    func testRadiusWriteFailureKeepsRecord() {
        let s = FakeSettingStore(); s.values[rid] = .number(20); s.failWrites = true
        let record = SettingRecord(original: nil, written: .number(20))
        s.records[rid] = record
        guard case .failed(_, let cmd) = SystemSettingRestore.restore(rid, store: s) else { return XCTFail("expected failure") }
        XCTAssertEqual(cmd, "defaults delete -g NSConvolutionOverride1")
        XCTAssertEqual(s.records[rid], record)
    }

    func testRestoreAllReportsPerSetting() {
        let s = FakeSettingStore(); s.failWrites = true
        s.values[rid] = .number(12)
        s.records[rid] = SettingRecord(original: nil, written: .number(12))
        let r = SystemSettingRestore.restoreAll(store: s)
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r.filter { $0.outcome.isFailure }.map { $0.id }, [.cornerRadius])
    }

    // MARK: record bookkeeping

    func testNextFirstWriteCapturesOriginal() {
        let r = SettingRecord.next(existing: nil, before: .bool(false), written: .bool(true))
        XCTAssertEqual(r, SettingRecord(original: .bool(false), written: .bool(true)))
        let a = SettingRecord.next(existing: nil, before: nil, written: .number(9))
        XCTAssertEqual(a, SettingRecord(original: nil, written: .number(9)))
    }

    func testNextSecondWriteKeepsOriginal() {
        let first = SettingRecord.next(existing: nil, before: .number(8), written: .number(20))
        let second = SettingRecord.next(existing: first, before: .number(20), written: .number(25))
        XCTAssertEqual(second, SettingRecord(original: .number(8), written: .number(25)))
    }

    func testNextNilWriteKeepsRecordWithAbsentWritten() {
        let first = SettingRecord.next(existing: nil, before: .number(8), written: .number(20))
        let cleared = SettingRecord.next(existing: first, before: .number(20), written: nil)
        XCTAssertEqual(cleared, SettingRecord(original: .number(8), written: nil))
        XCTAssertTrue(cleared.writtenKnown)
    }

    func testNextOnLegacyKeepsOriginalAndLearnsWritten() {
        let legacy = SettingRecord(originalText: "off", writtenText: nil)
        let r = SettingRecord.next(existing: legacy, before: .bool(true), written: .bool(true))
        XCTAssertEqual(r, SettingRecord(original: .bool(false), written: .bool(true)))
    }

    func testEncodeDecodeRoundTripAndLegacyDecode() {
        for v: SettingValue? in [nil, .bool(true), .bool(false), .number(12.5)] {
            XCTAssertEqual(SettingRecord.decode(SettingRecord.encode(v)), .some(v))
        }
        XCTAssertNil(SettingRecord.decode(nil))
        XCTAssertNil(SettingRecord.decode("garbage"))
        let legacy = SettingRecord(originalText: "on", writtenText: nil)
        XCTAssertTrue(legacy.originalKnown); XCTAssertFalse(legacy.writtenKnown)
        XCTAssertNil(legacy.writtenText)
        XCTAssertEqual(legacy.originalText, "on")
        let unknown = SettingRecord(originalText: nil, writtenText: nil)
        XCTAssertNil(unknown.originalText)
    }

    // MARK: failed write bookkeeping

    func testFailedWriteWithKeyUnchangedRestoresPreviousRecord() {
        let prev = SettingRecord(original: .bool(false), written: .bool(true))
        let attempted = SettingRecord.next(existing: prev, before: .bool(true), written: .bool(false))
        XCTAssertEqual(SettingRecord.afterFailedWrite(previous: prev, attempted: attempted, current: .bool(true)), prev)
    }

    func testFailedWriteThatTookEffectKeepsNewRecord() {
        let prev = SettingRecord(original: .number(8), written: .number(20))
        let attempted = SettingRecord.next(existing: prev, before: .number(20), written: .number(25))
        XCTAssertEqual(SettingRecord.afterFailedWrite(previous: prev, attempted: attempted, current: .number(25)), attempted)
    }

    func testFailedWriteWithUnknownStateAcceptsBothAndRestoreTouchesIt() {
        let prev = SettingRecord(original: .number(8), written: .number(20))
        let attempted = SettingRecord.next(existing: prev, before: .number(20), written: .number(25))
        let kept = SettingRecord.afterFailedWrite(previous: prev, attempted: attempted, current: .number(22))
        XCTAssertEqual(kept.acceptedWritten, [.number(20)]); XCTAssertEqual(kept.written, .number(25))
        // Tunluk's old value is still in place: restored, not "user changed".
        let s = FakeSettingStore(); s.values[rid] = .number(20); s.records[rid] = kept
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .restored)
        XCTAssertEqual(s.values[rid], .number(8))
        // A truly foreign value is still left alone.
        s.values[rid] = .number(22); s.records[rid] = kept
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .leftUserChanged)
    }

    private func chainAtoFailBFailC() -> SettingRecord {
        let a = SettingRecord.next(existing: nil, before: .number(8), written: .number(20))   // A verified
        let b = SettingRecord.next(existing: a, before: .number(20), written: .number(25))
        let afterB = SettingRecord.afterFailedWrite(previous: a, attempted: b, current: .number(22))   // unknown state
        let c = SettingRecord.next(existing: afterB, before: .number(20), written: .number(30))
        return SettingRecord.afterFailedWrite(previous: afterB, attempted: c, current: .number(20))    // key still A
    }

    func testChainedFailuresKeepEarlierValueAndRestoreIt() {
        let rec = chainAtoFailBFailC()
        XCTAssertEqual(rec.written, .number(30))
        XCTAssertEqual(rec.acceptedWritten, [.number(20), .number(25)])
        let s = FakeSettingStore(); s.values[rid] = .number(20); s.records[rid] = rec
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .restored)
        XCTAssertEqual(s.values[rid], .number(8))
    }

    func testChainedFailuresForeignValueUntouched() {
        let s = FakeSettingStore(); s.values[rid] = .number(99); s.records[rid] = chainAtoFailBFailC()
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .leftUserChanged)
        XCTAssertEqual(s.values[rid], .number(99))
    }

    func testSuccessfulWriteClearsAcceptedSet() {
        let rec = chainAtoFailBFailC()
        let next = SettingRecord.next(existing: rec, before: .number(20), written: .number(12))
        XCTAssertTrue(next.acceptedWritten.isEmpty)
        let tookEffect = SettingRecord.afterFailedWrite(previous: rec, attempted: next, current: .number(12))
        XCTAssertTrue(tookEffect.acceptedWritten.isEmpty)
    }

    func testAcceptedSetIsBoundedAndDeduped() {
        var rec = SettingRecord.next(existing: nil, before: .number(1), written: .number(10))
        for v in [11.0, 12, 13, 14, 15, 11, 16] {
            let att = SettingRecord.next(existing: rec, before: .number(1), written: .number(v))
            rec = SettingRecord.afterFailedWrite(previous: rec, attempted: att, current: .number(999))
        }
        XCTAssertLessThanOrEqual(rec.acceptedWritten.count, SettingRecord.maxAccepted)
        XCTAssertEqual(rec.acceptedWritten.count, Set(rec.acceptedWritten.map { SettingRecord.encode($0) }).count)
        XCTAssertFalse(rec.acceptedWritten.contains { $0 == rec.written })
    }

    func testLegacyRecordStaysPermissiveAfterFailedWrite() {
        let legacy = SettingRecord(originalText: "on", writtenText: nil)
        let att = SettingRecord.next(existing: legacy, before: .bool(true), written: .bool(false))
        XCTAssertEqual(SettingRecord.afterFailedWrite(previous: legacy, attempted: att, current: nil), legacy)
    }

    func testFailedFirstWriteKeepsAttemptedRecord() {
        let attempted = SettingRecord.next(existing: nil, before: .bool(false), written: .bool(true))
        XCTAssertEqual(SettingRecord.afterFailedWrite(previous: nil, attempted: attempted, current: .bool(false)), attempted)
        let s = FakeSettingStore(); s.values[id] = .bool(false); s.records[id] = attempted
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .alreadyOriginal)
    }

    func testAcceptedWrittenTextRoundTrip() {
        let r = SettingRecord(original: nil, written: .number(25), acceptedWritten: [.number(20), nil, .bool(true)])
        XCTAssertEqual(SettingRecord(originalText: r.originalText, writtenText: r.writtenText,
                                     acceptedWrittenText: r.acceptedWrittenText), r)
        XCTAssertNil(SettingRecord(original: nil, written: nil).acceptedWrittenText)
    }
}
