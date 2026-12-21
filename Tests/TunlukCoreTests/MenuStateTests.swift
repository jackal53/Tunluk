import XCTest
import Foundation
@testable import TunlukCore

final class MenuStateTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return c
    }
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testNextMidnightIsStartOfNextDay() {
        XCTAssertEqual(MenuState.nextMidnight(after: date(2026, 12, 20, 14, 30), calendar: cal), date(2026, 12, 21, 0, 0))
    }

    func testNextMidnightJustAfterMidnightGoesToFollowingDay() {
        XCTAssertEqual(MenuState.nextMidnight(after: date(2026, 12, 20, 0, 0), calendar: cal), date(2026, 12, 21, 0, 0))
    }

    func testNextMidnightCrossesYear() {
        XCTAssertEqual(MenuState.nextMidnight(after: date(2026, 12, 31, 23, 59), calendar: cal), date(2027, 1, 1, 0, 0))
    }

    func testOneHour() {
        let now = date(2026, 12, 20, 14, 30)
        XCTAssertEqual(MenuState.oneHour(from: now), date(2026, 12, 20, 15, 30))
    }

    func testPauseExpiry() {
        let now = date(2026, 12, 20, 14, 30)
        XCTAssertFalse(MenuState.pauseExpired(pausedUntil: nil, now: now))
        XCTAssertFalse(MenuState.pauseExpired(pausedUntil: now.addingTimeInterval(1), now: now))
        XCTAssertTrue(MenuState.pauseExpired(pausedUntil: now, now: now))
        XCTAssertTrue(MenuState.pauseExpired(pausedUntil: now.addingTimeInterval(-60), now: now))
    }

    func testStatus() {
        let now = date(2026, 12, 20, 14, 30)
        let later = now.addingTimeInterval(600)
        XCTAssertEqual(MenuState.status(enabled: true, pausedUntil: nil, now: now), .active)
        XCTAssertEqual(MenuState.status(enabled: true, pausedUntil: later, now: now), .active)
        XCTAssertEqual(MenuState.status(enabled: false, pausedUntil: later, now: now), .paused(until: later))
        XCTAssertEqual(MenuState.status(enabled: false, pausedUntil: now.addingTimeInterval(-1), now: now), .disabled)
        XCTAssertEqual(MenuState.status(enabled: false, pausedUntil: nil, now: now), .disabled)
    }

    func testLayoutActive() {
        let now = date(2026, 12, 20, 14, 30)
        let l = MenuState.layout(enabled: true, pausedUntil: nil, now: now, accessibilityGranted: true, hasTargetApp: true)
        XCTAssertTrue(l.showsAppSection)
        XCTAssertTrue(l.showsPause)
        XCTAssertFalse(l.showsResume)
        XCTAssertFalse(l.showsAccessibilityWarning)
    }

    func testLayoutPausedHidesAppSectionAndPause() {
        let now = date(2026, 12, 20, 14, 30)
        let l = MenuState.layout(enabled: false, pausedUntil: now.addingTimeInterval(60), now: now,
                                 accessibilityGranted: true, hasTargetApp: true)
        XCTAssertFalse(l.showsAppSection)
        XCTAssertFalse(l.showsPause)
        XCTAssertTrue(l.showsResume)
    }

    func testLayoutWithoutAccessibilityOrTarget() {
        let now = date(2026, 12, 20, 14, 30)
        let noPerm = MenuState.layout(enabled: true, pausedUntil: nil, now: now, accessibilityGranted: false, hasTargetApp: true)
        XCTAssertTrue(noPerm.showsAccessibilityWarning)
        XCTAssertFalse(noPerm.showsAppSection)
        let noApp = MenuState.layout(enabled: true, pausedUntil: nil, now: now, accessibilityGranted: true, hasTargetApp: false)
        XCTAssertFalse(noApp.showsAppSection)
    }

    func testTurkishDativeSuffix() {
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 14, minute: 30), "a")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 14, minute: 20), "ye")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 14, minute: 15), "e")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 9, minute: 6), "ya")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 9, minute: 47), "ye")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 9, minute: 59), "a")
    }

    func testTurkishDativeSuffixOnTheHour() {
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 13, minute: 0), "e")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 14, minute: 0), "e")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 16, minute: 0), "ya")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 20, minute: 0), "ye")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 10, minute: 0), "a")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 9, minute: 0), "a")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 12, minute: 0), "ye")
        XCTAssertEqual(MenuState.turkishDativeSuffix(hour: 21, minute: 0), "e")
    }

    func testTurkishUntilPhrase() {
        XCTAssertEqual(MenuState.turkishUntilPhrase(time: "14:30", hour: 14, minute: 30), "14:30'a kadar")
        XCTAssertEqual(MenuState.turkishUntilPhrase(time: "14:00", hour: 14, minute: 0), "14:00'e kadar")
        XCTAssertEqual(MenuState.turkishUntilPhrase(time: "00:00", hour: 0, minute: 0), "gece yarısına kadar")
    }
}
