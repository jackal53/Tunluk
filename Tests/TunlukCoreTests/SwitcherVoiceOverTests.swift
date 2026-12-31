import XCTest
@testable import TunlukCore

final class SwitcherVoiceOverTests: XCTestCase {
    func testOnlyCombinedControlOptionIsReservedForVoiceOver() {
        XCTAssertTrue(WindowSwitchLogic.isVoiceOverChord(control: true, option: true))
        XCTAssertFalse(WindowSwitchLogic.isVoiceOverChord(control: true, option: false))
        XCTAssertFalse(WindowSwitchLogic.isVoiceOverChord(control: false, option: true))
        XCTAssertFalse(WindowSwitchLogic.isVoiceOverChord(control: false, option: false))
    }
}
