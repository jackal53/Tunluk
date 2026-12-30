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

    func testMarginsKeyDeletedLaterIsExternalChange() {
        let s = FakeSettingStore()
        s.records[id] = SettingRecord(original: nil, written: .bool(false))
        XCTAssertNil(SystemSettingRestore.candidate(id, store: s))
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .leftUserChanged)
        XCTAssertNil(s.values[id])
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

    func testReturningToLegacyOriginalClosesRecordAfterVerification() {
        for original in ["on", "absent"] {
            let s = FakeSettingStore()
            let legacy = SettingRecord(originalText: original, writtenText: "off")
            let attempt = SettingRecord.next(existing: legacy, before: .bool(false), written: .bool(true))
            s.values[id] = .bool(true)
            s.records[id] = attempt.afterVerifiedWrite(id, previous: legacy, before: .bool(false))
            XCTAssertNil(s.records[id])
            XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .notTouchedByTunluk)
            XCTAssertEqual(s.values[id], .bool(true))
        }
    }

    func testExplicitKeepIsDifferentFromUnresolvedRecovery() {
        let s = FakeSettingStore()
        s.records[id] = SettingRecord(originalText: "on", writtenText: "off")
        s.values[id] = .bool(false)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .leftUnverifiable)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s) { _ in false }, .keptByRequest)
        XCTAssertEqual(s.values[id], .bool(false))
        XCTAssertNotNil(s.records[id])
    }

    func testLegacyMarginsRequireExplicitConfirmation() {
        for text in ["on", "absent"] {
            let s = FakeSettingStore()
            s.values[id] = .bool(false)
            s.records[id] = SettingRecord(originalText: text, writtenText: nil)
            XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .leftUnverifiable)
            XCTAssertEqual(s.values[id], .bool(false))
            XCTAssertEqual(SystemSettingRestore.restore(id, store: s) { review in
                XCTAssertEqual(review.current, .bool(false))
                XCTAssertEqual(review.target, .bool(true))
                return true
            }, .restoredLegacy)
            XCTAssertEqual(s.values[id], .bool(true))
        }
    }

    func testChangesDuringConfirmationInvalidateConsent() {
        let s = FakeSettingStore()
        s.values[rid] = .number(20)
        s.records[rid] = SettingRecord(originalText: "n:7", writtenText: "n:20")
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s) { _ in
            s.values[rid] = .number(12)
            return true
        }, .leftUserChanged)
        XCTAssertEqual(s.values[rid], .number(12))
    }

    func testLegacyMarginsAlreadyOriginalAndUnknownOriginal() {
        let s = FakeSettingStore(); s.values[id] = .bool(true)
        s.records[id] = SettingRecord(originalText: "on", writtenText: nil)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .alreadyOriginal)
        s.records[id] = SettingRecord(originalText: nil, writtenText: nil)
        XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .leftUnverifiable)
        XCTAssertEqual(s.values[id], .bool(true))
    }

    func testLegacyRadiusWithUnknownOriginalIsNeverDeleted() {
        let s = FakeSettingStore()
        s.records[rid] = SettingRecord(originalText: nil, writtenText: nil)
        for n in [6.5, 12, 17] {
            s.values[rid] = .number(n)
            XCTAssertNil(SystemSettingRestore.candidate(rid, store: s))
            XCTAssertEqual(SystemSettingRestore.restore(rid, store: s) { _ in true }, .leftUnverifiable)
            XCTAssertEqual(s.values[rid], .number(n))
        }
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

    func testNextOnLegacyCapturesCurrentValue() {
        let legacy = SettingRecord(originalText: "off", writtenText: nil)
        let r = SettingRecord.next(existing: legacy, before: .bool(true), written: .bool(true))
        XCTAssertEqual(r, SettingRecord(original: .bool(true), written: .bool(true)))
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

    func testFailedWriteNeverGrantsAutomaticOwnership() {
        for current in [SettingValue.bool(false), .bool(true)] {
            let attempted = SettingRecord.next(existing: nil, before: .bool(false), written: .bool(true))
            let record = SettingRecord.afterFailedWrite(previous: nil, attempted: attempted, current: current)
            XCTAssertFalse(record.verified)
            let s = FakeSettingStore()
            s.values[id] = .bool(true)
            s.records[id] = record
            XCTAssertEqual(SystemSettingRestore.restore(id, store: s), .leftUnverifiable)
            XCTAssertEqual(s.values[id], .bool(true))
        }
    }

    func testExternalChangeBecomesBaselineForNewWrite() {
        let s = FakeSettingStore()
        let old = SettingRecord(original: .number(7), written: .number(20))
        s.records[rid] = SettingRecord.next(existing: old, before: .number(12), written: .number(24))
        s.values[rid] = .number(24)
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .restored)
        XCTAssertEqual(s.values[rid], .number(12))
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .notTouchedByTunluk)
    }

    func testFailedRestoreRechecksBothValuesBeforeRetry() {
        let s = FakeSettingStore()
        s.failWrites = true
        s.records[id] = SettingRecord(original: .bool(false), written: .bool(true))
        s.values[id] = .bool(true)
        s.records[rid] = SettingRecord(original: .number(7), written: .number(20))
        s.values[rid] = .number(20)
        XCTAssertEqual(SystemSettingRestore.restoreAll(store: s).filter { $0.outcome.isFailure }.count, 2)
        XCTAssertEqual(s.records.count, 2)
        s.values[rid] = .number(12)
        s.failWrites = false
        XCTAssertEqual(SystemSettingRestore.restoreAll(store: s).map { $0.outcome }, [.restored, .leftUserChanged])
        XCTAssertEqual(s.values[rid], .number(12))
        XCTAssertTrue(s.records.isEmpty)
    }

    func testLegacyGuessesAreNotOwnership() {
        let s = FakeSettingStore()
        s.records[rid] = SettingRecord(originalText: "n:7", writtenText: "n:25", acceptedWrittenText: "n:20")
        s.values[rid] = .number(20)
        XCTAssertEqual(SystemSettingRestore.restore(rid, store: s), .leftUserChanged)
        XCTAssertEqual(s.values[rid], .number(20))
    }

    func testAcceptedWrittenTextRoundTrip() {
        let r = SettingRecord(original: nil, written: .number(25), acceptedWritten: [.number(20), nil, .bool(true)])
        XCTAssertEqual(SettingRecord(originalText: r.originalText, writtenText: r.writtenText,
                                     acceptedWrittenText: r.acceptedWrittenText).acceptedWritten, r.acceptedWritten)
        XCTAssertNil(SettingRecord(original: nil, written: nil).acceptedWrittenText)
    }
}
