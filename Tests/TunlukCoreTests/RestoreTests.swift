import XCTest
@testable import TunlukCore
final class SwitcherRestoreTests: XCTestCase {
    func testDelayedRestoreAndTemporaryTimeout() {
        var t = 0.0
        XCTAssertTrue(WindowSwitchLogic.awaitRestore(current: { true }, minimized: {
            t < 0.1 ? true : (t < 0.69 ? nil : false)
        }, now: { t }, pause: { t += 0.04 }))
        XCTAssertGreaterThanOrEqual(t, 0.69)
    }
    func testCancelledDuringRead() {
        var active = true
        XCTAssertFalse(WindowSwitchLogic.awaitRestore(current: { active }, minimized: {
            active = false
            return false
        }, now: { 0 }, pause: { XCTFail() }))
    }
    func testLateResponse() {
        var t = 0.0
        XCTAssertFalse(WindowSwitchLogic.awaitRestore(current: { true }, minimized: {
            t = 1.3
            return false
        }, now: { t }, pause: { XCTFail() }))
    }
    func testTimeout() {
        var t = 0.0
        XCTAssertFalse(WindowSwitchLogic.awaitRestore(current: { true }, minimized: { true },
            now: { t }, pause: { t += 0.04 }))
        XCTAssertLessThan(t, 1.25)
    }
}
