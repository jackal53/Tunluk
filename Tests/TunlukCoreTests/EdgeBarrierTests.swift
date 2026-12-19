import XCTest
import CoreGraphics
@testable import TunlukCore

final class EdgeBarrierTests: XCTestCase {
    private func disp(_ id: UInt32, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> DisplayInfo {
        let f = CGRect(x: x, y: y, width: w, height: h)
        return DisplayInfo(id: id, frame: f, visibleFrame: f)
    }

    private func barrier(_ displays: [DisplayInfo]) -> EdgeBarrier {
        var b = EdgeBarrier()
        b.setDisplays(displays)
        return b
    }

    private var sideBySide: [DisplayInfo] { [disp(1, 0, 0, 1920, 1080), disp(2, 1920, 0, 1920, 1080)] }

    /// Moves the cursor next to the seam on display 1 (slowly), returns the barrier ready for the crossing.
    private func approach(_ b: inout EdgeBarrier, y: CGFloat = 500) {
        _ = b.feed(point: CGPoint(x: 1900, y: y), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200)
        _ = b.feed(point: CGPoint(x: 1915, y: y), delta: CGVector(dx: 15, dy: 0), time: 0.01, speed: 300)
    }

    func testFastPassesStraightThrough() {
        var b = barrier(sideBySide)
        approach(&b)
        XCTAssertEqual(b.feed(point: CGPoint(x: 1940, y: 500), delta: CGVector(dx: 25, dy: 0), time: 0.02, speed: 2500), .pass)
        XCTAssertFalse(b.isHolding)
    }

    func testSlowHoldsAtSeam() {
        var b = barrier(sideBySide)
        approach(&b)
        let a = b.feed(point: CGPoint(x: 1922, y: 500), delta: CGVector(dx: 7, dy: 0), time: 0.02, speed: 400)
        XCTAssertEqual(a, .hold(CGPoint(x: 1919, y: 500)))
        XCTAssertTrue(b.isHolding)
    }

    func testPushThroughReleasesAfter80() {
        var b = barrier(sideBySide)
        approach(&b)
        _ = b.feed(point: CGPoint(x: 1922, y: 500), delta: CGVector(dx: 7, dy: 0), time: 0.02, speed: 400)   // push 2
        var t = 0.03
        var released: CGPoint?
        for _ in 0..<20 {
            let a = b.feed(point: CGPoint(x: 1919, y: 500), delta: CGVector(dx: 5, dy: 0), time: t, speed: 300)
            t += 0.01
            if case .release(let p) = a { released = p; break }
            XCTAssertEqual(a, .hold(CGPoint(x: 1919, y: 500)))
        }
        XCTAssertEqual(released, CGPoint(x: 1922, y: 500))
        XCTAssertFalse(b.isHolding)
        XCTAssertTrue(t < 0.3)   // released by distance, not by timeout
    }

    func testBelowPushThresholdStaysHeldInsideHoldTime() {
        var b = barrier(sideBySide)
        approach(&b)
        _ = b.feed(point: CGPoint(x: 1922, y: 500), delta: CGVector(dx: 7, dy: 0), time: 0.02, speed: 400)
        // 60 pt of push within 0.1 s: still held.
        let a = b.feed(point: CGPoint(x: 1919, y: 500), delta: CGVector(dx: 60, dy: 0), time: 0.12, speed: 300)
        XCTAssertEqual(a, .hold(CGPoint(x: 1919, y: 500)))
    }

    func testTimeoutLetsNextPushThrough() {
        var b = barrier(sideBySide)
        approach(&b)
        _ = b.feed(point: CGPoint(x: 1922, y: 500), delta: CGVector(dx: 7, dy: 0), time: 0.02, speed: 400)
        // Idle (no push) past the hold time: still held, e.g. waiting to drop.
        XCTAssertEqual(b.feed(point: CGPoint(x: 1919, y: 505), delta: CGVector(dx: 0, dy: 5), time: 0.5, speed: 50),
                       .hold(CGPoint(x: 1919, y: 505)))
        // First push after the timeout opens the barrier.
        XCTAssertEqual(b.feed(point: CGPoint(x: 1922, y: 505), delta: CGVector(dx: 3, dy: 0), time: 0.51, speed: 100),
                       .release(CGPoint(x: 1922, y: 505)))
    }

    func testMovingAlongTheEdgeKeepsHoldAndFollowsY() {
        var b = barrier(sideBySide)
        approach(&b)
        _ = b.feed(point: CGPoint(x: 1922, y: 500), delta: CGVector(dx: 7, dy: 0), time: 0.02, speed: 400)
        XCTAssertEqual(b.feed(point: CGPoint(x: 1919, y: 540), delta: CGVector(dx: 0, dy: 40), time: 0.05, speed: 300),
                       .hold(CGPoint(x: 1919, y: 540)))
    }

    func testBackingAwayEndsHold() {
        var b = barrier(sideBySide)
        approach(&b)
        _ = b.feed(point: CGPoint(x: 1922, y: 500), delta: CGVector(dx: 3, dy: 0), time: 0.02, speed: 400)   // push 1
        XCTAssertEqual(b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: -20, dy: 0), time: 0.05, speed: 300), .pass)
        XCTAssertFalse(b.isHolding)
    }

    func testOutsideOverlapNothingHappens() {
        // Display 2 is smaller and sits lower: y 0..300 has no neighbour.
        let ds = [disp(1, 0, 0, 1920, 1080), disp(2, 1920, 300, 1280, 720)]
        var b = barrier(ds)
        _ = b.feed(point: CGPoint(x: 1915, y: 100), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 100)
        // Display 1's edge there (macOS clamps the cursor): the next location is still display 1 -> pass, no hold.
        XCTAssertEqual(b.feed(point: CGPoint(x: 1919, y: 100), delta: CGVector(dx: 8, dy: 0), time: 0.01, speed: 100), .pass)
        XCTAssertFalse(b.isHolding)
        // Inside the overlap it holds.
        _ = b.feed(point: CGPoint(x: 1915, y: 600), delta: CGVector(dx: 5, dy: 0), time: 0.5, speed: 100)
        XCTAssertEqual(b.feed(point: CGPoint(x: 1921, y: 600), delta: CGVector(dx: 6, dy: 0), time: 0.51, speed: 100),
                       .hold(CGPoint(x: 1919, y: 600)))
    }

    func testSlidingOutOfOverlapEndsHold() {
        let ds = [disp(1, 0, 0, 1920, 1080), disp(2, 1920, 300, 1280, 720)]
        var b = barrier(ds)
        _ = b.feed(point: CGPoint(x: 1915, y: 320), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 100)
        XCTAssertEqual(b.feed(point: CGPoint(x: 1921, y: 320), delta: CGVector(dx: 6, dy: 0), time: 0.01, speed: 100),
                       .hold(CGPoint(x: 1919, y: 320)))
        XCTAssertEqual(b.feed(point: CGPoint(x: 1919, y: 250), delta: CGVector(dx: 0, dy: -70), time: 0.05, speed: 100), .pass)
        XCTAssertFalse(b.isHolding)
    }

    func testStackedDisplaysBothDirections() {
        // Display 2 above display 1 (y grows downward, so 2 has the smaller y).
        let ds = [disp(1, 0, 0, 1920, 1080), disp(2, 0, -1080, 1920, 1080)]
        var b = barrier(ds)
        _ = b.feed(point: CGPoint(x: 800, y: 20), delta: CGVector(dx: 0, dy: -10), time: 0, speed: 100)
        XCTAssertEqual(b.feed(point: CGPoint(x: 800, y: -3), delta: CGVector(dx: 0, dy: -9), time: 0.01, speed: 100),
                       .hold(CGPoint(x: 800, y: 1)))
        // Push 80 pt up: release just inside display 2.
        var result: EdgeBarrierAction = .pass
        var t = 0.02
        for _ in 0..<12 {
            result = b.feed(point: CGPoint(x: 800, y: 1), delta: CGVector(dx: 0, dy: -10), time: t, speed: 200)
            t += 0.01
            if case .release = result { break }
        }
        XCTAssertEqual(result, .release(CGPoint(x: 800, y: -2)))
        // And back down (display 2 -> 1) holds too.
        _ = b.feed(point: CGPoint(x: 800, y: -20), delta: CGVector(dx: 0, dy: -5), time: 1.0, speed: 100)
        _ = b.feed(point: CGPoint(x: 800, y: -10), delta: CGVector(dx: 0, dy: 10), time: 1.01, speed: 100)
        XCTAssertEqual(b.feed(point: CGPoint(x: 800, y: 4), delta: CGVector(dx: 0, dy: 14), time: 1.02, speed: 100),
                       .hold(CGPoint(x: 800, y: -1)))
    }

    func testLeftwardCrossingAndRelease() {
        var b = barrier(sideBySide)
        _ = b.feed(point: CGPoint(x: 1940, y: 400), delta: CGVector(dx: -5, dy: 0), time: 0, speed: 100)
        XCTAssertEqual(b.feed(point: CGPoint(x: 1915, y: 400), delta: CGVector(dx: -25, dy: 0), time: 0.01, speed: 600),
                       .hold(CGPoint(x: 1921, y: 400)))
        XCTAssertEqual(b.feed(point: CGPoint(x: 1921, y: 400), delta: CGVector(dx: -85, dy: 0), time: 0.05, speed: 600),
                       .release(CGPoint(x: 1918, y: 400)))
    }

    func testMismatchedSizesSeamRange() {
        let seams = EdgeSeam.seams(in: [disp(1, 0, 0, 1920, 1080), disp(2, 1920, 200, 1280, 720)])
        let right = seams.first { $0.from == 1 && $0.to == 2 }
        XCTAssertEqual(right?.range.lowerBound, 200)
        XCTAssertEqual(right?.range.upperBound, 920)
        XCTAssertEqual(seams.count, 2)
    }

    func testDisplaysOnlyTouchingAtCornerHaveNoSeam() {
        XCTAssertEqual(EdgeSeam.seams(in: [disp(1, 0, 0, 100, 100), disp(2, 100, 100, 100, 100)]).count, 0)
    }

    func testResetDropsHold() {
        var b = barrier(sideBySide)
        approach(&b)
        _ = b.feed(point: CGPoint(x: 1922, y: 500), delta: CGVector(dx: 7, dy: 0), time: 0.02, speed: 400)
        b.reset()
        XCTAssertFalse(b.isHolding)
    }

    /// While the cursor is detached the event point stays frozen at the hold point; only deltas move the barrier.
    func testHeldWorksOnAccumulatedDeltasNotPoints() {
        var b = barrier(sideBySide)
        approach(&b)
        let hold = b.feed(point: CGPoint(x: 1922, y: 500), delta: CGVector(dx: 7, dy: 0), time: 0.02, speed: 400)
        XCTAssertEqual(hold, .hold(CGPoint(x: 1919, y: 500)))
        let frozen = CGPoint(x: 1919, y: 500)
        var t = 0.03
        var released: CGPoint?
        for i in 0..<40 {
            let a = b.feed(point: frozen, delta: CGVector(dx: 4, dy: 1), time: t, speed: 0)
            t += 0.005
            if case .release(let p) = a { released = p; break }
            XCTAssertEqual(a, .hold(CGPoint(x: 1919, y: 501 + CGFloat(i))))
        }
        XCTAssertNotNil(released)
        XCTAssertEqual(released?.x, 1922)
        XCTAssertFalse(b.isHolding)
    }

    func testBackOffWithFrozenPointPasses() {
        var b = barrier(sideBySide)
        approach(&b)
        _ = b.feed(point: CGPoint(x: 1922, y: 500), delta: CGVector(dx: 7, dy: 0), time: 0.02, speed: 400)
        let frozen = CGPoint(x: 1919, y: 500)
        XCTAssertEqual(b.feed(point: frozen, delta: CGVector(dx: -5, dy: 0), time: 0.03, speed: 100), .hold(frozen))
        XCTAssertEqual(b.feed(point: frozen, delta: CGVector(dx: -20, dy: 0), time: 0.04, speed: 100), .pass)
        XCTAssertFalse(b.isHolding)
    }
}
