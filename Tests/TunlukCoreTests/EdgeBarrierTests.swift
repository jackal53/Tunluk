import XCTest
import CoreGraphics
@testable import TunlukCore

final class EdgeBarrierTests: XCTestCase {
    private func disp(_ id: UInt32, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> DisplayInfo {
        let f = CGRect(x: x, y: y, width: w, height: h)
        return DisplayInfo(id: id, frame: f, visibleFrame: f)
    }

    /// zone 0: approach braking off (tests of the hold / crossing logic on their own).
    private func barrier(_ displays: [DisplayInfo], zone: CGFloat = 0) -> EdgeBarrier {
        var c = EdgeBarrierConfig()
        c.brakeZone = zone
        var b = EdgeBarrier(config: c)
        b.setDisplays(displays)
        return b
    }

    private func point(_ a: EdgeBarrierAction) -> CGPoint? {
        switch a {
        case .hold(let p), .brake(let p), .release(let p): return p
        case .pass: return nil
        }
    }

    private func assertPoint(_ a: EdgeBarrierAction, _ x: CGFloat, _ y: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
        guard let p = point(a) else { return XCTFail("no point in \(a)", file: file, line: line) }
        XCTAssertEqual(p.x, x, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(p.y, y, accuracy: 0.001, file: file, line: line)
    }

    /// Feeds raw deltas (cursor point frozen) until the barrier releases; returns every action up to and including it.
    private func drive(_ b: inout EdgeBarrier, delta: CGVector, from t0: TimeInterval, max n: Int = 200) -> [EdgeBarrierAction] {
        var out: [EdgeBarrierAction] = []
        var t = t0
        for _ in 0..<n {
            let a = b.feed(point: .zero, delta: delta, time: t, speed: 100)
            t += 0.005
            out.append(a)
            if case .release = a { break }
        }
        return out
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
        var holds = 0
        var rest: [EdgeBarrierAction] = []
        for _ in 0..<20 {
            let a = b.feed(point: CGPoint(x: 1919, y: 500), delta: CGVector(dx: 5, dy: 0), time: t, speed: 300)
            t += 0.01
            if case .hold = a { XCTAssertEqual(a, .hold(CGPoint(x: 1919, y: 500))); holds += 1; continue }
            rest.append(a)
            break
        }
        XCTAssertEqual(holds, 15)                  // 2 + 15*5 < 80, the 16th event reaches 80
        XCTAssertTrue(t < 0.3)                     // by distance, not by timeout
        XCTAssertFalse(b.isHolding)
        XCTAssertTrue(b.isBraking)                 // crossing continues braked, no 2 pt jump
        assertPoint(rest[0], 1920.5, 500)          // 1919 + 5*0.3
        let tail = drive(&b, delta: CGVector(dx: 5, dy: 0), from: t)
        assertPoint(tail.last!, 1923.5, 500)       // >= 3 pt inside display 2, then handed back
        XCTAssertFalse(b.isBraking)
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
        assertPoint(b.feed(point: CGPoint(x: 1922, y: 505), delta: CGVector(dx: 3, dy: 0), time: 0.51, speed: 100),
                    1919.9, 505)
        XCTAssertFalse(b.isHolding)
        XCTAssertTrue(b.isBraking)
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
        let result = drive(&b, delta: CGVector(dx: 0, dy: -10), from: 0.02).last!
        guard case .release(let rp) = result else { return XCTFail("no release") }
        XCTAssertEqual(rp.x, 800)
        XCTAssertTrue(rp.y <= -3 && rp.y > -7)   // a few pt inside display 2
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
        // 85 pt of push breaks the barrier; the braked step (-25.5) lands well inside display 1 -> handed back.
        assertPoint(b.feed(point: CGPoint(x: 1921, y: 400), delta: CGVector(dx: -85, dy: 0), time: 0.05, speed: 600),
                    1895.5, 400)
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
        var i = 0
        var last: EdgeBarrierAction = .pass
        while i < 40 {
            last = b.feed(point: frozen, delta: CGVector(dx: 4, dy: 1), time: t, speed: 0)
            t += 0.005
            guard case .hold = last else { break }
            XCTAssertEqual(last, .hold(CGPoint(x: 1919, y: 501 + CGFloat(i))))
            i += 1
        }
        guard case .brake = last else { return XCTFail("expected braked crossing, got \(last)") }
        XCTAssertFalse(b.isHolding)
        let tail = drive(&b, delta: CGVector(dx: 4, dy: 1), from: t)
        XCTAssertTrue((point(tail.last!)?.x ?? 0) >= 1923)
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

    // MARK: approach brake

    func testBrakeStartsInZoneWhenSlowAndMovingToward() {
        var b = barrier(sideBySide, zone: 24)
        XCTAssertEqual(b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200), .brake(CGPoint(x: 1900, y: 500)))
        XCTAssertTrue(b.isBraking)
    }

    func testNoBrakeOutsideZoneOrAwayOrFastOrOutsideOverlap() {
        var b = barrier(sideBySide, zone: 24)
        XCTAssertEqual(b.feed(point: CGPoint(x: 1800, y: 500), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200), .pass)
        XCTAssertEqual(b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: -5, dy: 0), time: 0.01, speed: 200), .pass)
        XCTAssertEqual(b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: 30, dy: 0), time: 0.02, speed: 2500), .pass)
        XCTAssertFalse(b.isBraking)
        let ds = [disp(1, 0, 0, 1920, 1080), disp(2, 1920, 300, 1280, 720)]
        var c = barrier(ds, zone: 24)
        XCTAssertEqual(c.feed(point: CGPoint(x: 1900, y: 100), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200), .pass)
    }

    func testBrakedPointMath() {
        var b = barrier(sideBySide, zone: 24)
        _ = b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200)
        // Across the seam 0.3, along the seam 1.0; the event point is ignored while braking.
        assertPoint(b.feed(point: .zero, delta: CGVector(dx: 10, dy: 4), time: 0.01, speed: 200), 1903, 504)
        assertPoint(b.feed(point: .zero, delta: CGVector(dx: 10, dy: -9), time: 0.02, speed: 200), 1906, 495)
    }

    func testBrakeReachesSeamAndHolds() {
        var b = barrier(sideBySide, zone: 24)
        _ = b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200)
        XCTAssertEqual(b.feed(point: .zero, delta: CGVector(dx: 70, dy: 0), time: 0.01, speed: 200), .hold(CGPoint(x: 1919, y: 500)))
        XCTAssertTrue(b.isHolding)
        XCTAssertFalse(b.isBraking)
    }

    func testFullPassIsContinuousAndGradual() {
        var b = barrier(sideBySide, zone: 24)
        _ = b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200)
        let acts = drive(&b, delta: CGVector(dx: 5, dy: 0), from: 0.01)
        var xs: [CGFloat] = [1900]
        var sawHold = false
        for a in acts {
            if case .hold = a { sawHold = true }
            if let p = point(a) { xs.append(p.x) }
        }
        XCTAssertTrue(sawHold)
        // No step ever jumps by more than the raw delta (no 2 pt jump at hold start or crossing).
        for (a, c) in zip(xs, xs.dropFirst()) { XCTAssertTrue(abs(c - a) <= 5.0001) }
        XCTAssertGreaterThanOrEqual(xs.last!, 1923)
        guard case .release = acts.last! else { return XCTFail("no release") }
        XCTAssertFalse(b.isBraking)
        XCTAssertFalse(b.isHolding)
    }

    func testBackingOutOfZoneReleasesAtBrakedPoint() {
        var b = barrier(sideBySide, zone: 24)
        _ = b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200)
        // -100 raw => -30 braked: 1870 is 50 pt from the seam, outside the 24 pt zone.
        XCTAssertEqual(b.feed(point: .zero, delta: CGVector(dx: -100, dy: 0), time: 0.01, speed: 200), .release(CGPoint(x: 1870, y: 500)))
        XCTAssertFalse(b.isBraking)
    }

    func testSlidingOffOverlapWhileBrakingReleases() {
        let ds = [disp(1, 0, 0, 1920, 1080), disp(2, 1920, 300, 1280, 720)]
        var b = barrier(ds, zone: 24)
        _ = b.feed(point: CGPoint(x: 1900, y: 320), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200)
        guard case .release = b.feed(point: .zero, delta: CGVector(dx: 0, dy: -40), time: 0.01, speed: 200) else { return XCTFail() }
        XCTAssertFalse(b.isBraking)
    }

    func testSpeedingUpWhileBrakingStopsInterfering() {
        var b = barrier(sideBySide, zone: 24)
        _ = b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200)
        guard case .release = b.feed(point: .zero, delta: CGVector(dx: 8, dy: 0), time: 0.01, speed: 3000) else { return XCTFail() }
        XCTAssertFalse(b.isBraking)
    }

    func testBackingOffDuringCrossingReleases() {
        var b = barrier(sideBySide, zone: 24)
        _ = b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200)
        _ = b.feed(point: .zero, delta: CGVector(dx: 70, dy: 0), time: 0.01, speed: 200)   // hold
        _ = b.feed(point: .zero, delta: CGVector(dx: 90, dy: 0), time: 0.02, speed: 200)   // breaks -> crossing, 1919+27 -> past settle
        XCTAssertFalse(b.isBraking)
    }

    func testResetDropsBrake() {
        var b = barrier(sideBySide, zone: 24)
        _ = b.feed(point: CGPoint(x: 1900, y: 500), delta: CGVector(dx: 5, dy: 0), time: 0, speed: 200)
        b.reset()
        XCTAssertFalse(b.isBraking)
    }

    func testVerticalSeamBrake() {
        let ds = [disp(1, 0, 0, 1920, 1080), disp(2, 0, 1080, 1920, 1080)]   // 2 below 1
        var b = barrier(ds, zone: 24)
        _ = b.feed(point: CGPoint(x: 800, y: 1060), delta: CGVector(dx: 0, dy: 5), time: 0, speed: 200)
        assertPoint(b.feed(point: .zero, delta: CGVector(dx: 7, dy: 10), time: 0.01, speed: 200), 807, 1063)
    }
}
