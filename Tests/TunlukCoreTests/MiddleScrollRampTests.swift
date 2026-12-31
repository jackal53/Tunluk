import XCTest
import CoreGraphics
@testable import TunlukCore

final class MiddleScrollRampTests: XCTestCase {
    func testSyntheticHeldDragAcrossRefreshRates() {
        // Offset 108 gives 1300 points/s, rising linearly to 2600 over
        // two seconds. One more second at full speed gives 6500 points
        // minus the distance still stored in the velocity filter.
        for fps in [60, 90, 120, 144, 165] {
            var ramp = MiddleScrollLogic.VerticalRamp()
            var velocity: CGFloat = 0
            var remainder: CGFloat = 0
            var emitted = 0
            let dt = 1.0 / Double(fps)
            for _ in 0..<(3 * fps) {
                let target = ramp.speed(offset: 108, dt: dt)
                let delta = MiddleScrollLogic.advance(&velocity, target: target, dt: dt, gliding: false)
                emitted += Int(MiddleScrollLogic.take(&remainder, adding: delta))
            }
            XCTAssertEqual(CGFloat(emitted) + remainder, 6500 - 2600 * 0.055, accuracy: 0.001, "fps \(fps)")
        }
    }

    func testRampResetsOnReversalAndDeadZone() {
        var ramp = MiddleScrollLogic.VerticalRamp()
        let first = ramp.speed(offset: 108, dt: 0.01)
        for _ in 0..<250 { _ = ramp.speed(offset: 108, dt: 0.01) }
        XCTAssertEqual(ramp.speed(offset: 108, dt: 0.01), 2600)
        XCTAssertEqual(ramp.speed(offset: -108, dt: 0.01), -first)
        XCTAssertEqual(ramp.heading, -1)
        XCTAssertEqual(ramp.speed(offset: -8, dt: 0.01), 0)
        XCTAssertEqual(ramp.heading, 0)
        XCTAssertEqual(ramp.speed(offset: -108, dt: 0.01), -first)
    }
}
