import XCTest
import CoreGraphics
@testable import TunlukCore

final class BoundaryRegressionTests: XCTestCase {
    func testCancelIgnoresLateEventsAndAllowsNextDrag() {
        var drag = DragStateMachine()
        drag.mouseDown(onWindow: true)
        drag.windowDidMove()
        drag.zoneChanged(.leftHalf)
        drag.cancel()
        drag.windowDidMove()
        drag.zoneChanged(.rightHalf)
        XCTAssertNil(drag.mouseUp())
        XCTAssertEqual(drag.phase, .idle)
        drag.mouseDown(onWindow: true)
        drag.windowDidMove()
        drag.zoneChanged(.rightHalf)
        XCTAssertEqual(drag.mouseUp(), .rightHalf)
        XCTAssertNil(drag.mouseUp())
    }

    func testLostMouseUpDoesNotCommitStalePreviewOnNextClick() {
        var drag = DragStateMachine()
        drag.mouseDown(onWindow: true)
        drag.windowDidMove()
        drag.zoneChanged(.leftHalf)
        drag.mouseDown(onWindow: false)
        XCTAssertNil(drag.mouseUp())
        XCTAssertEqual(drag.phase, .idle)
    }

    func testBottomThirdHistoryCannotCrossDisplays() {
        let frame = CGRect(x: -1200, y: -300, width: 1200, height: 800)
        let display = DisplayInfo(id: 2, frame: frame, visibleFrame: frame)
        let point = CGPoint(x: -600, y: 499)
        let detector = EdgeDetector()
        func zone(after id: UInt32) -> SnapZone? {
            let prior = Detection(zone: .leftThird, displayID: id, viaSharedEdge: false)
            return detector.detect(point: point, displays: [display], current: prior)?.zone
        }
        XCTAssertEqual(zone(after: 2), .leftTwoThirds)
        XCTAssertEqual(zone(after: 1), .centerThird)
        XCTAssertNil(detector.detect(point: point, displays: [], current: nil))
    }

    func testStackedDisplaySeamHasNoMiddleZones() {
        let upper = CGRect(x: 0, y: -800, width: 1200, height: 800)
        let lower = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let displays = [DisplayInfo(id: 1, frame: lower, visibleFrame: lower),
                        DisplayInfo(id: 2, frame: upper, visibleFrame: upper)]
        let detector = EdgeDetector()
        // Lower display top edge (maximize) and upper display bottom edge: no zone.
        XCTAssertNil(detector.detect(point: CGPoint(x: 600, y: 2), displays: displays, current: nil))
        XCTAssertNil(detector.detect(point: CGPoint(x: 600, y: -2), displays: displays, current: nil))
        // Side edges and corners still work.
        XCTAssertNotNil(detector.detect(point: CGPoint(x: 2, y: 400), displays: displays, current: nil))
        XCTAssertNotNil(detector.detect(point: CGPoint(x: 2, y: 2), displays: displays, current: nil))
    }

    func testVerticalLinkedResizePreservesFarEdgeAtMinimumHeight() {
        let initial = CGRect(x: -900, y: -700, width: 900, height: 300)
        let below = CGRect(x: -900, y: -392, width: 900, height: 392)
        let expanded = CGRect(x: -900, y: -700, width: 900, height: 670)
        let result = Neighbors.linkedFrame(neighbor: below, edge: .bottom, initialA: initial,
                                           currentA: expanded, gap: 8, minSize: 120)
        XCTAssertEqual(result, CGRect(x: -900, y: -120, width: 900, height: 120))
    }
}
