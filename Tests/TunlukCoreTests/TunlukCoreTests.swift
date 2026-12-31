import XCTest
import CoreGraphics
@testable import TunlukCore

final class WindowSwitchLogicTests: XCTestCase {
    func testBatchSearchPreservesOrderingAndLocale() {
        let entries = [("IŞIK", "Çizim"), ("İş", "Notlar"), ("İş", "窗口")]
        for (query, result) in [("  ısık  ", [0]), ("iş", [1, 2]), ("窗口", [2]),
                                ("  ", [0, 1, 2]), ("çizim", [0]), ("absent", [])] {
            XCTAssertEqual(WindowSwitchLogic.filteredIndices(entries, query: query), result)
        }
    }

    func testOtherSpaceCandidateRule() {
        func ok(layer: Int = 0, on: Bool = false, title: String = "Doc", w: Double = 800, h: Double = 600,
                a: Double = 1, hidden: Bool = false) -> Bool {
            WindowSwitchLogic.isOtherSpaceCandidate(layer: layer, isOnScreen: on, title: title,
                                                    width: w, height: h, alpha: a, appHidden: hidden)
        }
        XCTAssertTrue(ok())
        XCTAssertFalse(ok(layer: 25))
        XCTAssertFalse(ok(on: true))
        XCTAssertFalse(ok(title: ""))
        XCTAssertFalse(ok(w: 1512, h: 38))
        XCTAssertFalse(ok(w: 199))
        XCTAssertFalse(ok(h: 99))
        XCTAssertFalse(ok(a: 0))
        XCTAssertFalse(ok(hidden: true))
        XCTAssertEqual(WindowSwitchLogic.dedupeKey(pid: 1, title: "a", x: 0, y: 0, width: 10, height: 10),
                       WindowSwitchLogic.dedupeKey(pid: 1, title: "a", x: 0.2, y: 0, width: 10, height: 10))
    }
    func testTurkishSearchAndSelection() {
        let entries = [("İstanbul Raporu", "Notlar"), ("Pencere", "Çizim"), ("Fatura", "Muhasebe")]
        XCTAssertEqual(WindowSwitchLogic.filteredIndices(entries, query: "istanbul"), [0])
        XCTAssertEqual(WindowSwitchLogic.filteredIndices(entries, query: "cizim"), [1])
        XCTAssertEqual(WindowSwitchLogic.filteredIndices(entries, query: "MUHASEBE"), [2])
        XCTAssertEqual(WindowSwitchLogic.filteredIndices(entries, query: ""), [0, 1, 2])
        XCTAssertEqual(WindowSwitchLogic.clampedSelection(5, count: 2), 1)
        XCTAssertEqual(WindowSwitchLogic.clampedSelection(-2, count: 2), 0)
        XCTAssertNil(WindowSwitchLogic.clampedSelection(0, count: 0))
    }
    func testMRUAndVisibleOrdering() {
        let entries = [WindowSwitchLogic.Entry(id: 10, visible: true, zOrder: 1),
                       .init(id: 20, visible: true, zOrder: 0),
                       .init(id: 30, visible: false, zOrder: nil)]
        XCTAssertEqual(WindowSwitchLogic.ordered(entries, mru: [30, 20]), [20, 30, 10])
        XCTAssertEqual(WindowSwitchLogic.ordered(entries, mru: []), [20, 10, 30])
        XCTAssertEqual(WindowSwitchLogic.ordered(entries, mru: [10, 30]), [20, 10, 30])
    }

    func testWrapAndQuickTap() {
        XCTAssertEqual(WindowSwitchLogic.initialSelection(count: 3), 1)
        XCTAssertEqual(WindowSwitchLogic.initialSelection(count: 3, backwards: true), 2)
        XCTAssertEqual(WindowSwitchLogic.step(2, count: 3), 0)
        XCTAssertEqual(WindowSwitchLogic.step(0, count: 3, backwards: true), 2)
        XCTAssertNil(WindowSwitchLogic.step(0, count: 0))
    }
}

// Displays in global top-left coordinates.
private let mainDisplay = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                      visibleFrame: CGRect(x: 0, y: 33, width: 1512, height: 880))
// External monitor to the LEFT of the main one (negative x), different height.
private let leftDisplay = DisplayInfo(id: 2, frame: CGRect(x: -2560, y: -200, width: 2560, height: 1440),
                                      visibleFrame: CGRect(x: -2560, y: -175, width: 2560, height: 1415))

final class LayoutTests: XCTestCase {
    func testHalvesShareExactBoundary() {
        let v = CGRect(x: 0, y: 33, width: 1511, height: 880)
        let l = LayoutEngine.frame(for: .leftHalf, in: v)
        let r = LayoutEngine.frame(for: .rightHalf, in: v)
        XCTAssertEqual(l.maxX, r.minX)
        XCTAssertEqual(l.minX, 0)
        XCTAssertEqual(r.maxX, 1511)
        XCTAssertEqual(l.height, 880)
    }

    func testQuartersAndGap() {
        let v = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let tl = LayoutEngine.frame(for: .topLeft, in: v, gap: 10)
        let br = LayoutEngine.frame(for: .bottomRight, in: v, gap: 10)
        XCTAssertEqual(tl, CGRect(x: 10, y: 10, width: 485, height: 385))
        XCTAssertEqual(br, CGRect(x: 505, y: 405, width: 485, height: 385))
        XCTAssertEqual(br.minX - tl.maxX, 10)   // inner gap equals outer gap
    }

    func testThirdsCoverWidth() {
        let v = CGRect(x: -2560, y: 0, width: 2560, height: 1400)
        let a = LayoutEngine.frame(for: .leftThird, in: v)
        let b = LayoutEngine.frame(for: .centerThird, in: v)
        let c = LayoutEngine.frame(for: .rightThird, in: v)
        XCTAssertEqual(a.maxX, b.minX)
        XCTAssertEqual(b.maxX, c.minX)
        XCTAssertEqual(c.maxX, 0)
    }

    func testAnchoredOriginForTooWideWindow() {
        let v = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let target = LayoutEngine.frame(for: .rightHalf, in: v)
        let o = LayoutEngine.anchoredOrigin(for: CGSize(width: 600, height: 800), target: target, zone: .rightHalf, visible: v)
        XCTAssertEqual(o, CGPoint(x: 400, y: 0))   // right edge stays on screen edge
    }
}

final class EdgeDetectorTests: XCTestCase {
    let det = EdgeDetector()

    func testEarlyTriggerBeforeReachingEdge() {
        XCTAssertEqual(det.detect(point: CGPoint(x: 29, y: 500), displays: [mainDisplay], current: nil)?.zone, .leftHalf)
        XCTAssertNil(det.detect(point: CGPoint(x: 31, y: 500), displays: [mainDisplay], current: nil))
        XCTAssertEqual(det.detect(point: CGPoint(x: 1511, y: 500), displays: [mainDisplay], current: nil)?.zone, .rightHalf)
        XCTAssertEqual(det.detect(point: CGPoint(x: 700, y: 10), displays: [mainDisplay], current: nil)?.zone, .maximize)
    }

    func testHysteresisPreventsFlicker() {
        let active = det.detect(point: CGPoint(x: 10, y: 500), displays: [mainDisplay], current: nil)
        XCTAssertEqual(active?.zone, .leftHalf)
        // 40 pt: outside enter distance but inside release distance -> stays.
        XCTAssertEqual(det.detect(point: CGPoint(x: 40, y: 500), displays: [mainDisplay], current: active)?.zone, .leftHalf)
        XCTAssertNil(det.detect(point: CGPoint(x: 46, y: 500), displays: [mainDisplay], current: active))
    }

    func testCorners() {
        XCTAssertEqual(det.detect(point: CGPoint(x: 5, y: 60), displays: [mainDisplay], current: nil)?.zone, .topLeft)
        XCTAssertEqual(det.detect(point: CGPoint(x: 1500, y: 950), displays: [mainDisplay], current: nil)?.zone, .bottomRight)
        XCTAssertEqual(det.detect(point: CGPoint(x: 70, y: 5), displays: [mainDisplay], current: nil)?.zone, .topLeft)
    }

    func testBottomEdgeOnByDefaultAndCanBeTurnedOff() {
        XCTAssertEqual(det.detect(point: CGPoint(x: 700, y: 975), displays: [mainDisplay], current: nil)?.zone, .centerThird)
        var c = EdgeConfig(); c.bottomEdgeSnaps = false
        XCTAssertNil(EdgeDetector(config: c).detect(point: CGPoint(x: 700, y: 975), displays: [mainDisplay], current: nil))
    }

    func testBottomEdgeThirdsWidenTowardTheMiddle() {
        var c = EdgeConfig(); c.bottomEdgeSnaps = true
        let d = EdgeDetector(config: c)
        func hit(_ x: CGFloat, _ previous: Detection? = nil) -> Detection? {
            d.detect(point: CGPoint(x: x, y: 975), displays: [mainDisplay], current: previous)
        }
        XCTAssertEqual(hit(300)?.zone, .leftThird)
        XCTAssertEqual(hit(1200)?.zone, .rightThird)
        let left = hit(700, hit(300))
        XCTAssertEqual(left?.zone, .leftTwoThirds)
        XCTAssertEqual(hit(800, left)?.zone, .leftTwoThirds)          // stays while in the middle
        XCTAssertEqual(hit(700, hit(1200))?.zone, .rightTwoThirds)
        XCTAssertEqual(hit(1200, left)?.zone, .rightThird)
        // Held zones use the release distance (40 pt: outside enter, inside release).
        XCTAssertEqual(d.detect(point: CGPoint(x: 300, y: 942), displays: [mainDisplay], current: hit(300))?.zone, .leftThird)
    }

    func testSharedEdgeNeedsToBeAlmostTouched() {
        let both = [mainDisplay, leftDisplay]
        // 35 pt from the shared boundary: outside the 30 pt band.
        XCTAssertNil(det.detect(point: CGPoint(x: 35, y: 500), displays: both, current: nil))
        let d = det.detect(point: CGPoint(x: 15, y: 500), displays: both, current: nil)
        XCTAssertEqual(d?.zone, .leftHalf)
        XCTAssertEqual(d?.viaSharedEdge, true)
        // Outer left edge of the external monitor (negative coords) is early-snap.
        let outer = det.detect(point: CGPoint(x: -2540, y: 600), displays: both, current: nil)
        XCTAssertEqual(outer?.zone, .leftHalf)
        XCTAssertEqual(outer?.displayID, 2)
        XCTAssertEqual(outer?.viaSharedEdge, false)
    }

    func testSharedEdgeOnlyWhereDisplaysOverlap() {
        // Main display's left edge at y=950 is below the external monitor (ends y=1240)… it overlaps;
        // use a short external monitor instead.
        let short = DisplayInfo(id: 3, frame: CGRect(x: -800, y: 0, width: 800, height: 400),
                                visibleFrame: CGRect(x: -800, y: 0, width: 800, height: 400))
        let d = det.detect(point: CGPoint(x: 20, y: 700), displays: [mainDisplay, short], current: nil)
        XCTAssertEqual(d?.zone, .leftHalf)
        XCTAssertEqual(d?.viaSharedEdge, false)
    }

    func testAdaptiveFastApproachTriggersEarlier() {
        var c = EdgeConfig(); c.adaptive = true
        let a = EdgeDetector(config: c)
        let fast = CGVector(dx: -2500, dy: 0)
        XCTAssertEqual(a.detect(point: CGPoint(x: 40, y: 500), velocity: fast, displays: [mainDisplay], current: nil)?.zone, .leftHalf)
        let slow = CGVector(dx: -50, dy: 0)
        XCTAssertNil(a.detect(point: CGPoint(x: 20, y: 500), velocity: slow, displays: [mainDisplay], current: nil))
        let leaving = CGVector(dx: 900, dy: 0)
        XCTAssertNil(a.detect(point: CGPoint(x: 20, y: 500), velocity: leaving, displays: [mainDisplay], current: nil))
    }
}

final class GeometryTests: XCTestCase {
    func testFlipIsInvolution() {
        let r = CGRect(x: -100, y: 40, width: 300, height: 200)
        XCTAssertEqual(Geometry.flip(Geometry.flip(r, primaryHeight: 982), primaryHeight: 982), r)
        XCTAssertEqual(Geometry.flip(CGRect(x: 0, y: 0, width: 1512, height: 949), primaryHeight: 982).minY, 33)
    }

    func testDisplayLookupAndBoundary() {
        let both = [mainDisplay, leftDisplay]
        XCTAssertEqual(Geometry.display(at: CGPoint(x: 0, y: 100), in: both)?.id, 1)
        XCTAssertEqual(Geometry.display(at: CGPoint(x: -1, y: 100), in: both)?.id, 2)
        XCTAssertEqual(Geometry.display(at: CGPoint(x: 1512, y: 100), in: both)?.id, 1)   // pinned at far edge
    }

    func testDisconnectAndReconnectLeftMonitor() {
        let original = CGRect(x: -1400, y: 120, width: 700, height: 480)
        let both = [mainDisplay, leftDisplay]
        XCTAssertEqual(Geometry.ensureVisible(original, displays: both), original)
        let recovered = Geometry.ensureVisible(original, displays: [mainDisplay])
        XCTAssertTrue(mainDisplay.visibleFrame.contains(recovered))
        XCTAssertEqual(Geometry.ensureVisible(recovered, displays: both), recovered)
        XCTAssertEqual(Geometry.display(at: original.origin, in: both)?.id, leftDisplay.id)
    }

    func testEnsureVisibleAfterMonitorUnplugged() {
        let lost = CGRect(x: -2000, y: 100, width: 800, height: 600)
        let r = Geometry.ensureVisible(lost, displays: [mainDisplay])
        XCTAssertTrue(mainDisplay.visibleFrame.contains(r))
        XCTAssertEqual(r.size, lost.size)
        let fine = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertEqual(Geometry.ensureVisible(fine, displays: [mainDisplay]), fine)
    }
}

final class RestoreTests: XCTestCase {
    func testCursorKeepsRelativePosition() {
        let snapped = CGRect(x: 0, y: 33, width: 756, height: 880)
        let cursor = CGPoint(x: 567, y: 45)   // 75 % across the title bar
        let r = RestorePlacement.frame(current: snapped, restoreSize: CGSize(width: 400, height: 300), cursor: cursor)
        XCTAssertEqual(r.minX, 267)            // 567 - 0.75 * 400
        XCTAssertEqual(r.minY, 33)             // same grab offset (12 pt)
        XCTAssertEqual(r.size, CGSize(width: 400, height: 300))
        XCTAssertTrue(r.contains(cursor))
    }

    func testOriginalSurvivesChainedSnapsAndManualResize() {
        var s = RestoreStore()
        let original = CGRect(x: 200, y: 200, width: 500, height: 400)
        let left = CGRect(x: 0, y: 33, width: 756, height: 880)
        s.recordSnap(windowID: 7, SnapRecord(originalFrame: original, snappedFrame: left, zone: .leftHalf, displayID: 1))
        let taken = s.takeIfStillSnapped(windowID: 7, currentFrame: left.offsetBy(dx: 30, dy: 5))
        XCTAssertEqual(taken?.originalFrame, original)
        XCTAssertEqual(s.count, 0)
        // Re-snapped elsewhere with the same original, then resized by the user.
        s.recordSnap(windowID: 7, SnapRecord(originalFrame: taken!.originalFrame, snappedFrame: left, zone: .rightHalf, displayID: 1))
        XCTAssertNil(s.takeIfStillSnapped(windowID: 7, currentFrame: CGRect(x: 0, y: 0, width: 900, height: 880)))
    }

    func testCapacityBound() {
        var s = RestoreStore(capacity: 3)
        for i in 0..<10 {
            s.recordSnap(windowID: UInt32(i), SnapRecord(originalFrame: .zero, snappedFrame: .zero, zone: .maximize, displayID: 1))
        }
        XCTAssertEqual(s.count, 3)
        XCTAssertNotNil(s.record(for: 9))
        XCTAssertNil(s.record(for: 0))
    }
}

final class StateMachineTests: XCTestCase {
    func testHappyPath() {
        var m = DragStateMachine()
        m.mouseDown(onWindow: true)
        XCTAssertEqual(m.phase, .potentialDrag)
        m.zoneChanged(.leftHalf)                 // ignored before a real drag
        XCTAssertEqual(m.phase, .potentialDrag)
        m.windowDidMove()
        m.zoneChanged(.leftHalf)
        XCTAssertEqual(m.phase, .previewActive(.leftHalf))
        XCTAssertEqual(m.mouseUp(), .leftHalf)
        XCTAssertEqual(m.phase, .idle)
    }

    func testTextSelectionAndCancel() {
        var m = DragStateMachine()
        m.mouseDown(onWindow: true)
        m.notAWindowDrag()
        m.windowDidMove()
        XCTAssertEqual(m.phase, .idle)

        m.mouseDown(onWindow: true)
        m.windowDidMove()
        m.zoneChanged(.maximize)
        m.cancel()
        m.zoneChanged(.leftHalf)                 // no preview after Esc
        XCTAssertNil(m.mouseUp())
    }
}

final class VelocityTests: XCTestCase {
    func testSmoothedVelocityAndPause() {
        var v = VelocityTracker()
        v.smoothing = 1
        v.add(CGPoint(x: 0, y: 0), at: 1.0)
        v.add(CGPoint(x: 10, y: 0), at: 1.01)
        XCTAssertEqual(v.velocity.dx, 1000, accuracy: 0.01)
        v.add(CGPoint(x: 10, y: 0), at: 1.5)     // long pause
        XCTAssertEqual(v.velocity.dx, 0)
    }
}

final class NeighborTests: XCTestCase {
    let v = CGRect(x: 0, y: 33, width: 1000, height: 880)

    func testFillsRemainingSpaceNextToSnappedWindow() {
        let left30 = CGRect(x: 0, y: 33, width: 300, height: 880)
        let r = Neighbors.fillRemaining(zone: .rightHalf, visible: v, gap: 0, others: [left30])
        XCTAssertEqual(r, CGRect(x: 300, y: 33, width: 700, height: 880))
        // A floating (not full-height) window does not count.
        let floating = CGRect(x: 0, y: 200, width: 300, height: 400)
        XCTAssertNil(Neighbors.fillRemaining(zone: .rightHalf, visible: v, gap: 0, others: [floating]))
    }

    func testLinkedResizeMovesSharedBorder() {
        let a = CGRect(x: 0, y: 33, width: 500, height: 880)
        let b = CGRect(x: 500, y: 33, width: 500, height: 880)
        let found = Neighbors.adjacent(to: a, candidates: [b], gap: 0)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.edge, .right)
        let a2 = CGRect(x: 0, y: 33, width: 600, height: 880)
        XCTAssertEqual(Neighbors.linkedFrame(neighbor: b, edge: .right, initialA: a, currentA: a2, gap: 0),
                       CGRect(x: 600, y: 33, width: 400, height: 880))
        XCTAssertEqual(Neighbors.linkedFrame(neighbor: b, edge: .right, initialA: a, currentA: a, gap: 0), b)
    }
}

final class SnapBarTests: XCTestCase {
    func testBarCentredBelowMenuBarAndHitTesting() {
        let visible = CGRect(x: 0, y: 33, width: 1512, height: 880)
        let bar = SnapBar.frame(on: visible)
        XCTAssertEqual(bar.midX, 756, accuracy: 1)
        XCTAssertEqual(bar.minY, 41)
        // Centre of the 65 % cell of the second layout.
        let c = SnapBar.cellFrame(layout: 1, cell: 0, in: bar)
        let hit = SnapBar.hit(CGPoint(x: c.midX, y: c.midY), bar: bar)
        XCTAssertEqual(hit?.layout, 1)
        XCTAssertEqual(hit?.cell, 0)
        XCTAssertNil(SnapBar.hit(CGPoint(x: bar.minX + 2, y: bar.minY + 2), bar: bar))   // padding
    }

    func testSixtyFiveThirtyFiveFramesAndAnchors() {
        let v = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let left = LayoutEngine.frame(unit: SnapBar.layouts[1][0], in: v)
        let right = LayoutEngine.frame(unit: SnapBar.layouts[1][1], in: v)
        XCTAssertEqual(left, CGRect(x: 0, y: 0, width: 650, height: 800))
        XCTAssertEqual(right, CGRect(x: 650, y: 0, width: 350, height: 800))
        XCTAssertEqual(SnapZone.anchorZone(forUnit: SnapBar.layouts[1][1]), .rightHalf)
        XCTAssertEqual(SnapZone.anchorZone(forUnit: SnapBar.layouts[4][2]), .bottomRight)
        XCTAssertEqual(SnapZone.anchorZone(forUnit: SnapBar.layouts[3][1]), .centerThird)
    }
}

final class RestorePersistenceTests: XCTestCase {
    func testStoreExportImportRoundTripKeepsOrder() throws {
        var store = RestoreStore(capacity: 8)
        for (i, id) in [UInt32(10), 20, 30].enumerated() {
            store.recordSnap(windowID: id, SnapRecord(originalFrame: CGRect(x: 10 * i, y: 20, width: 800, height: 600),
                                                      snappedFrame: CGRect(x: 0, y: 0, width: 756, height: 880),
                                                      zone: .leftHalf, displayID: 1))
        }
        let data = try JSONEncoder().encode(store.export())
        let entries = try JSONDecoder().decode([RestoreStore.Entry].self, from: data)
        var loaded = RestoreStore(capacity: 8)
        loaded.load(entries)
        XCTAssertEqual(loaded.export(), store.export())
        XCTAssertEqual(loaded.export().map(\.windowID), [10, 20, 30])
        XCTAssertEqual(loaded.record(for: 20)?.zone, .leftHalf)
    }

    func testLooksSnapped() {
        let v = CGRect(x: 0, y: 33, width: 1512, height: 880)
        XCTAssertTrue(SnapHeuristics.looksSnapped(LayoutEngine.frame(for: .leftHalf, in: v, gap: 8), visible: v, gaps: [8, 0]))
        XCTAssertTrue(SnapHeuristics.looksSnapped(v, visible: v, gaps: [8, 0]))
        XCTAssertTrue(SnapHeuristics.looksSnapped(LayoutEngine.frame(for: .maximize, in: v, gap: 8), visible: v, gaps: [8, 0]))
        let cell = LayoutEngine.frame(unit: SnapBar.layouts[1][0], in: v, gap: 8)
        XCTAssertTrue(SnapHeuristics.looksSnapped(cell, visible: v, gaps: [8, 0]))
        XCTAssertFalse(SnapHeuristics.looksSnapped(CGRect(x: 123, y: 211, width: 777, height: 543), visible: v, gaps: [8, 0]))
    }

    func testNormalSize() {
        let v = CGRect(x: 0, y: 33, width: 1512, height: 880)
        let s = SnapHeuristics.normalSize(current: CGSize(width: 1512, height: 880), visible: v)
        XCTAssertEqual(s?.width ?? 0, (1512 * 0.55).rounded())
        XCTAssertEqual(s?.height ?? 0, (880 * 0.70).rounded())
        XCTAssertNil(SnapHeuristics.normalSize(current: CGSize(width: 700, height: 500), visible: v))
    }
}

final class ReviewFixTests: XCTestCase {
    func testBootTimeMismatchDropsRecords() throws {
        let rec = SnapRecord(originalFrame: CGRect(x: 1, y: 2, width: 800, height: 600),
                             snappedFrame: CGRect(x: 0, y: 0, width: 500, height: 800),
                             zone: .leftHalf, displayID: 1, ownerPID: 42)
        let snap = RestoreSnapshot(bootTime: 1000, entries: [RestoreStore.Entry(windowID: 7, record: rec)])
        XCTAssertEqual(snap.validEntries(currentBootTime: 1000).count, 1)
        XCTAssertEqual(snap.validEntries(currentBootTime: 2000).count, 0)
        XCTAssertEqual(snap.validEntries(currentBootTime: nil).count, 0)
        // Legacy data without boot time counts as mismatch.
        let legacy = RestoreSnapshot(bootTime: nil, entries: snap.entries)
        XCTAssertEqual(legacy.validEntries(currentBootTime: 1000).count, 0)
        // Round trip keeps ownerPID; old records without it decode.
        let back = try JSONDecoder().decode(RestoreSnapshot.self, from: JSONEncoder().encode(snap))
        XCTAssertEqual(back.entries.first?.record.ownerPID, 42)
    }

    func testOwnerPIDMismatchRejectsRecord() {
        var store = RestoreStore()
        let rec = SnapRecord(originalFrame: CGRect(x: 0, y: 0, width: 800, height: 600),
                             snappedFrame: CGRect(x: 0, y: 0, width: 500, height: 800),
                             zone: .leftHalf, displayID: 1, ownerPID: 42)
        store.recordSnap(windowID: 5, rec)
        XCTAssertNil(store.takeIfStillSnapped(windowID: 5, currentFrame: rec.snappedFrame, ownerPID: 43))
        store.recordSnap(windowID: 5, rec)
        XCTAssertEqual(store.takeIfStillSnapped(windowID: 5, currentFrame: rec.snappedFrame, ownerPID: 42), rec)
    }

    func testLinkedNeighboursOnlyOnSameDisplay() {
        let a = CGRect(x: 0, y: 33, width: 500, height: 880)
        let other = CGRect(x: 500, y: 33, width: 500, height: 880)   // centre x = 750
        let display1 = CGRect(x: 0, y: 0, width: 500, height: 1000)  // `other` lies on the next display
        XCTAssertEqual(Neighbors.adjacent(to: a, candidates: [other], gap: 0, region: display1).count, 0)
        XCTAssertEqual(Neighbors.adjacent(to: a, candidates: [other], gap: 0,
                                          region: CGRect(x: 0, y: 0, width: 1000, height: 1000)).count, 1)
    }

    func testRestorePlacementClampedIntoVisibleFrame() {
        let visible = CGRect(x: 0, y: 33, width: 1000, height: 800)
        let snapped = CGRect(x: 0, y: 33, width: 500, height: 800)
        let r = RestorePlacement.frame(current: snapped, restoreSize: CGSize(width: 400, height: 300),
                                       cursor: CGPoint(x: 5, y: 40), visible: visible)
        XCTAssertEqual(r.minX, 1)                       // already inside: unchanged
        let right = CGRect(x: 500, y: 33, width: 500, height: 800)
        let r2 = RestorePlacement.frame(current: right, restoreSize: CGSize(width: 900, height: 300),
                                        cursor: CGPoint(x: 995, y: 40), visible: visible)
        XCTAssertTrue(visible.contains(r2))
        let r3 = RestorePlacement.frame(current: snapped, restoreSize: CGSize(width: 400, height: 300),
                                        cursor: CGPoint(x: 0, y: 40), visible: CGRect(x: 50, y: 33, width: 1000, height: 800))
        XCTAssertEqual(r3.minX, 50)                     // unclamped 0 < visible.minX
    }

    func testSnapBarClampedOnNarrowScreen() {
        let narrow = CGRect(x: 100, y: 33, width: 400, height: 700)
        let bar = SnapBar.frame(on: narrow)
        XCTAssertTrue(bar.minX >= narrow.minX && bar.maxX <= narrow.maxX)
        let lastTile = SnapBar.tileFrame(SnapBar.layouts.count - 1, in: bar)
        XCTAssertTrue(lastTile.maxX <= bar.maxX)
        let c = SnapBar.cellFrame(layout: 0, cell: 0, in: bar)
        XCTAssertEqual(SnapBar.hit(CGPoint(x: c.midX, y: c.midY), bar: bar)?.layout, 0)
        // Wide screens unchanged.
        XCTAssertEqual(SnapBar.frame(on: CGRect(x: 0, y: 33, width: 1512, height: 880)).width, SnapBar.size.width)
    }
}

final class MultiDisplayLayoutTests: XCTestCase {
    private let big = DisplayInfo(id: 10, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                  visibleFrame: CGRect(x: 0, y: 25, width: 2560, height: 1415))
    private let laptop = DisplayInfo(id: 11, frame: CGRect(x: 2560, y: 328, width: 1710, height: 1112),
                                     visibleFrame: CGRect(x: 2560, y: 360, width: 1710, height: 1080))
    private let portrait = DisplayInfo(id: 12, frame: CGRect(x: -1080, y: 0, width: 1080, height: 1920),
                                       visibleFrame: CGRect(x: -1080, y: 25, width: 1080, height: 1895))
    private var all: [DisplayInfo] { [big, laptop, portrait] }

    func testSharedBandOnlyWhereDisplaysTouch() {
        let det = EdgeDetector()
        // Right edge of the big display, facing the laptop (y 328...1440): shared.
        let shared = det.detect(point: CGPoint(x: 2550, y: 800), displays: all, current: nil)
        XCTAssertEqual(shared?.zone, .rightHalf)
        XCTAssertEqual(shared?.displayID, 10)
        XCTAssertEqual(shared?.viaSharedEdge, true)
        // Same edge above the laptop's top (y < 328): outer edge, no dwell needed.
        let outer = det.detect(point: CGPoint(x: 2550, y: 200), displays: all, current: nil)
        XCTAssertEqual(outer?.zone, .rightHalf)
        XCTAssertEqual(outer?.viaSharedEdge, false)
    }

    func testNegativeXPortraitDisplay() {
        let det = EdgeDetector()
        let outerLeft = det.detect(point: CGPoint(x: -1070, y: 960), displays: all, current: nil)
        XCTAssertEqual(outerLeft?.zone, .leftHalf)
        XCTAssertEqual(outerLeft?.displayID, 12)
        XCTAssertEqual(outerLeft?.viaSharedEdge, false)
        // Its right edge touches the big display (portrait y 0...1920 overlaps 0...1440).
        let inner = det.detect(point: CGPoint(x: -10, y: 960), displays: all, current: nil)
        XCTAssertEqual(inner?.zone, .rightHalf)
        XCTAssertEqual(inner?.displayID, 12)
        XCTAssertEqual(inner?.viaSharedEdge, true)
        // Below the big display (y > 1440) the portrait's right edge is outer.
        let below = det.detect(point: CGPoint(x: -10, y: 1700), displays: all, current: nil)
        XCTAssertEqual(below?.viaSharedEdge, false)
    }

    func testSharedMarginFollowsTriggerDistance() {
        var c = EdgeConfig()
        c.triggerDistance = 3
        c.releaseDistance = c.triggerDistance + 15
        c.sharedEdgeMargin = min(30, c.triggerDistance)
        c.sharedEdgeRelease = c.sharedEdgeMargin + 15
        let det = EdgeDetector(config: c)
        XCTAssertNil(det.detect(point: CGPoint(x: 2550, y: 800), displays: all, current: nil))
        XCTAssertEqual(det.detect(point: CGPoint(x: 2558, y: 800), displays: all, current: nil)?.viaSharedEdge, true)
        // Outer edge with "off" (3 pt): released at trigger + 15, not at 30.
        let held = Detection(zone: .rightHalf, displayID: 10, viaSharedEdge: false)
        XCTAssertNotNil(det.detect(point: CGPoint(x: 2545, y: 200), displays: all, current: held))
        XCTAssertNil(det.detect(point: CGPoint(x: 2535, y: 200), displays: all, current: held))
    }

    func testFillRemainingPicksQualifyingWindow() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let others = [CGRect(x: 0, y: 100, width: 400, height: 600), CGRect(x: 0, y: 0, width: 300, height: 800)]
        let r = Neighbors.fillRemaining(zone: .rightHalf, visible: visible, gap: 0, others: others)
        XCTAssertEqual(r, CGRect(x: 300, y: 0, width: 700, height: 800))
    }
}

final class PlacementAssistLayoutTests: XCTestCase {
    func testEveryPaletteCellKeepsSiblingOrder() {
        for layout in SnapBar.layouts {
            for i in layout.indices {
                var expected = layout
                let filled = expected.remove(at: i)
                XCTAssertEqual(PlacementAssistLayout.remaining(in: layout, filled: filled), expected)
            }
        }
    }

    func testEdgeLayouts() {
        XCTAssertEqual(PlacementAssistLayout.remaining(after: .rightHalf), [SnapZone.leftHalf.unitRect])
        XCTAssertEqual(PlacementAssistLayout.remaining(after: .centerThird), [SnapZone.leftThird, .rightThird].map(\.unitRect))
        XCTAssertEqual(PlacementAssistLayout.remaining(after: .topRight), [SnapZone.topLeft, .bottomLeft, .bottomRight].map(\.unitRect))
        XCTAssertEqual(PlacementAssistLayout.remaining(after: .rightTwoThirds), [SnapZone.leftThird.unitRect])
        XCTAssertEqual(PlacementAssistLayout.remaining(after: .maximize), [])
    }
}


final class SwitchOrderRobustnessTests: XCTestCase {
    func testDuplicateMRUIdsDoNotCrashAndKeepFirstRank() {
        let e = [WindowSwitchLogic.Entry(id: 1, visible: true, zOrder: 5),
                 WindowSwitchLogic.Entry(id: 2, visible: true, zOrder: 3),
                 WindowSwitchLogic.Entry(id: 3, visible: true, zOrder: 9)]
        XCTAssertEqual(WindowSwitchLogic.ordered(e, mru: [3, 1, 3, 1]), [2, 3, 1])
    }

    func testDuplicateEntriesAreStable() {
        let e = [WindowSwitchLogic.Entry(id: 7, visible: true, zOrder: 1),
                 WindowSwitchLogic.Entry(id: 7, visible: true, zOrder: 1),
                 WindowSwitchLogic.Entry(id: 8, visible: false, zOrder: nil)]
        XCTAssertEqual(WindowSwitchLogic.ordered(e, mru: []), [7, 7, 8])
    }
}

final class MiddleScrollLogicTests: XCTestCase {
    func testSmallMovementStaysAClick() {
        XCTAssertFalse(MiddleScrollLogic.isDrag(dx: 5, dy: 5))
        XCTAssertTrue(MiddleScrollLogic.isDrag(dx: 0, dy: 9))
        XCTAssertEqual(MiddleScrollLogic.speed(offset: 8), 0)
    }

    func testSpeedFollowsDirectionAndIsCapped() {
        XCTAssertTrue(MiddleScrollLogic.speed(offset: 100) > MiddleScrollLogic.speed(offset: 50))
        XCTAssertEqual(MiddleScrollLogic.speed(offset: -50), -MiddleScrollLogic.speed(offset: 50))
        XCTAssertEqual(MiddleScrollLogic.speed(offset: 5000), MiddleScrollLogic.maxSpeed)
    }

    func testSpeedGrowsFasterThanDistanceAndWithTime() {
        XCTAssertTrue(MiddleScrollLogic.speed(offset: 208) > 2 * MiddleScrollLogic.speed(offset: 108))
        XCTAssertEqual(MiddleScrollLogic.speed(offset: 100, held: 2), 2 * MiddleScrollLogic.speed(offset: 100))
        XCTAssertEqual(MiddleScrollLogic.boost(held: 10), MiddleScrollLogic.maxBoost)
    }

    func testScrollDistanceAcrossRefreshRates() {
        func distance(_ fps: Int) -> CGFloat {
            var velocity: CGFloat = 0
            var distance: CGFloat = 0
            for target: CGFloat in [800, 200, -600, 0] {
                for _ in 0..<fps {
                    distance += MiddleScrollLogic.advance(&velocity, target: target, dt: 1 / Double(fps), gliding: target == 0)
                }
            }
            return distance
        }
        XCTAssertEqual(distance(60), distance(120), accuracy: 0.0001)
        XCTAssertEqual(distance(60), distance(144), accuracy: 0.0001)
        XCTAssertEqual(distance(60), distance(165), accuracy: 0.0001)
    }

    func testScrollDropsMissedFramesAt165Hz() {
        var cadence = MiddleScrollLogic.Cadence(fps: 165)
        let frame = 1.0 / 165
        XCTAssertEqual(cadence.step(elapsed: 0.08, interval: frame), frame, accuracy: 1e-9)
        XCTAssertEqual(cadence.step(elapsed: 0.08, interval: 0.08), frame, accuracy: 1e-9)
        XCTAssertEqual(cadence.step(elapsed: frame, interval: frame), frame, accuracy: 1e-9)
        XCTAssertEqual(cadence.step(elapsed: 0), 0)
        XCTAssertEqual(cadence.step(elapsed: 0.05), frame, accuracy: 1e-9)
    }

    func testScrollStallImmediatelyAfterSwitchTo165Hz() {
        var cadence = MiddleScrollLogic.Cadence(fps: 60)
        let frame = 1.0 / 165
        _ = cadence.step(elapsed: 1.0 / 60, interval: 1.0 / 60)
        XCTAssertEqual(cadence.step(elapsed: frame, interval: frame), frame, accuracy: 1e-9)
        XCTAssertEqual(cadence.step(elapsed: 2 * frame, interval: 2 * frame), frame, accuracy: 1e-9)
    }

    func testScrollJitterAndRefreshChange() {
        var cadence = MiddleScrollLogic.Cadence(fps: 165)
        let frame = 1.0 / 165
        for factor in [0.91, 1.09, 0.95, 1.05] {
            XCTAssertEqual(cadence.step(elapsed: frame * factor, interval: frame), frame, accuracy: 1e-9)
        }
        for _ in 0..<20 { _ = cadence.step(elapsed: 1.0 / 60, interval: 1.0 / 60) }
        XCTAssertEqual(cadence.step(elapsed: 1.0 / 60, interval: 1.0 / 60), 1.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(cadence.step(elapsed: frame, interval: frame), frame, accuracy: 1e-9)
    }

    func testScrollAcceleratesGraduallyAndBrakesFasterThanGlide() {
        var velocity: CGFloat = 0
        let first = MiddleScrollLogic.advance(&velocity, target: 600, dt: 1.0 / 60, gliding: false)
        let next = MiddleScrollLogic.advance(&velocity, target: 600, dt: 1.0 / 60, gliding: false)
        XCTAssertTrue(first > 0 && first < next && next < 10)
        var glide = velocity
        let brakeDistance = MiddleScrollLogic.advance(&velocity, target: 0, dt: 0.05, gliding: false)
        let glideDistance = MiddleScrollLogic.advance(&glide, target: 0, dt: 0.05, gliding: true)
        XCTAssertTrue(brakeDistance > 0 && brakeDistance < glideDistance)
        XCTAssertTrue(velocity < glide)
    }

    func testScrollReversalAndDuplicateFrame() {
        var velocity: CGFloat = 600
        XCTAssertEqual(MiddleScrollLogic.advance(&velocity, target: -600, dt: 0, gliding: false), 0)
        XCTAssertEqual(velocity, 600)
        for _ in 0..<2 {
            _ = MiddleScrollLogic.advance(&velocity, target: -600, dt: 1.0 / 60, gliding: false)
        }
        XCTAssertTrue(velocity < 0)
    }

    func testFractionsAreCarriedOver() {
        var remainder: CGFloat = 0
        XCTAssertEqual(MiddleScrollLogic.take(&remainder, adding: 0.6), 0)
        XCTAssertEqual(MiddleScrollLogic.take(&remainder, adding: 0.6), 1)
    }
}

final class KeyboardTilingTests: XCTestCase {
    private func act(_ k: Int64, c: Bool = true, s: Bool = false, m: Bool = false, o: Bool = false) -> KeyboardTilingAction? {
        KeyboardTiling.action(keyCode: k, control: c, shift: s, command: m, option: o)
    }

    func testHomeEndMapToHalves() {
        XCTAssertEqual(act(115), .left)
        XCTAssertEqual(act(119), .right)
    }

    func testShiftSelectsPair() {
        XCTAssertEqual(act(115, s: true), .pairLeft)
        XCTAssertEqual(act(119, s: true), .pairRight)
    }

    func testCommandOrOptionPassesThrough() {
        XCTAssertNil(act(115, m: true))
        XCTAssertNil(act(119, o: true))
    }

    func testPlainArrowsAndMissingControlPassThrough() {
        XCTAssertNil(act(123, s: true))
        XCTAssertNil(act(124, s: true))
        XCTAssertNil(act(115, c: false))
    }
}


final class JustifiedRowsLayoutTests: XCTestCase {
    private let gap: CGFloat = 6, insetX: CGFloat = 24, extra: CGFloat = 48
    private func lay(_ size: CGSize, _ aspects: [CGFloat], cap: CGFloat = 320) -> [CGRect] {
        PlacementAssistLayout.justifiedRows(in: size, aspects: aspects, gap: gap, insetX: insetX, extraHeight: extra, maxThumbHeight: cap)
    }
    private func rows(_ f: [CGRect]) -> [[CGRect]] {
        var out: [[CGRect]] = []
        for r in f { if let last = out.last?.first, abs(last.minY - r.minY) < 0.5 { out[out.count - 1].append(r) } else { out.append([r]) } }
        return out
    }
    private let mixed: [CGFloat] = [0.75, 1.6, 1.78, 1.0, 0.9]

    func testInsideAreaNoOverlapAndOrder() {
        let size = CGSize(width: 708, height: 880)
        for aspects in [mixed, [1.6], [1, 2], Array(repeating: 1.5, count: 12), (0..<25).map { CGFloat(0.6 + 0.07 * Double($0)) }] {
            let f = lay(size, aspects)
            XCTAssertEqual(f.count, aspects.count)
            let area = CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01)
            for (i, a) in f.enumerated() {
                XCTAssertTrue(area.contains(a))
                for b in f[(i + 1)...] { XCTAssertTrue(a.intersection(b).isNull || a.intersection(b).width < 0.01 || a.intersection(b).height < 0.01) }
            }
            // reading order: rows top->bottom, left->right inside a row
            for (a, b) in zip(f, f.dropFirst()) {
                XCTAssertTrue(b.minY > a.minY + 0.5 || (abs(b.minY - a.minY) < 0.5 && b.minX >= a.maxX))
            }
        }
    }

    func testRowsShareHeightAndFillWidth() {
        let size = CGSize(width: 708, height: 880)
        let rs = rows(lay(size, mixed))
        for r in rs { XCTAssertEqual(Set(r.map { ($0.height * 100).rounded() }).count, 1) }
        for r in rs.dropLast() { XCTAssertEqual(r.last!.maxX - r.first!.minX, size.width, accuracy: 0.5) }
    }

    func testThumbnailAspectPreserved() {
        let f = lay(CGSize(width: 708, height: 880), mixed)
        for (r, a) in zip(f, mixed) { XCTAssertEqual((r.width - insetX) / (r.height - extra), a, accuracy: 0.01) }
    }

    func testSingleWindowCappedAndCentered() {
        let size = CGSize(width: 700, height: 900)
        let f = lay(size, [1.5], cap: 300)
        XCTAssertEqual(f.count, 1)
        XCTAssertEqual(f[0].height - extra, 300, accuracy: 0.01)
        XCTAssertEqual(f[0].midX, size.width / 2, accuracy: 0.5)
        XCTAssertEqual(f[0].midY, size.height / 2, accuracy: 0.5)
    }

    func testManyWindowsStillFit() {
        let size = CGSize(width: 600, height: 700)
        let f = lay(size, (0..<40).map { _ in 1.6 })
        XCTAssertEqual(f.count, 40)
        XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01).contains(f.reduce(f[0]) { $0.union($1) }))
    }

    func testLastRowNotTallerThanPrevious() {
        let rs = rows(lay(CGSize(width: 708, height: 880), [1.6, 1.6, 1.6, 1.6, 1.6, 1.6, 1.6]))
        if rs.count > 1 { XCTAssertLessThanOrEqual(rs.last![0].height, rs[rs.count - 2][0].height + 0.01) }
    }

    func testAspectClampAndInvalid() {
        XCTAssertEqual(PlacementAssistLayout.clampedAspect(10), 2.5)
        XCTAssertEqual(PlacementAssistLayout.clampedAspect(0.1), 0.5)
        XCTAssertEqual(PlacementAssistLayout.clampedAspect(.nan), 1.6)
        XCTAssertTrue(lay(CGSize(width: 500, height: 500), []).isEmpty)
    }

    func testVerticalNeighborPicksNearestCenterInAdjacentRow() {
        let frames = [CGRect(x: 0, y: 0, width: 100, height: 50), CGRect(x: 110, y: 0, width: 300, height: 50),
                      CGRect(x: 0, y: 60, width: 200, height: 50), CGRect(x: 210, y: 60, width: 200, height: 50),
                      CGRect(x: 50, y: 120, width: 300, height: 50)]
        XCTAssertEqual(PlacementAssistLayout.verticalNeighbor(frames: frames, from: 0, down: true), 2)
        XCTAssertEqual(PlacementAssistLayout.verticalNeighbor(frames: frames, from: 1, down: true), 3)
        XCTAssertEqual(PlacementAssistLayout.verticalNeighbor(frames: frames, from: 4, down: false), 2)
        XCTAssertNil(PlacementAssistLayout.verticalNeighbor(frames: frames, from: 0, down: false))
        XCTAssertNil(PlacementAssistLayout.verticalNeighbor(frames: frames, from: 4, down: true))
        XCTAssertNil(PlacementAssistLayout.verticalNeighbor(frames: frames, from: 9, down: true))
    }
}


final class MiddleScrollPolicyTests: XCTestCase {
    typealias P = MiddleScrollPolicy
    func testBundleDeny() {
        for id in ["org.blenderfoundation.blender", "com.figma.Desktop", "com.adobe.Photoshop", "com.adobe.illustrator",
                   "com.unity3d.UnityEditor5.x", "com.valvesoftware.steam", "com.apple.FinalCut", "com.blackmagic-design.DaVinciResolve"] {
            XCTAssertTrue(P.isDeniedBundle(id))
        }
        for id in ["com.apple.Safari", "com.apple.dt.Xcode", "com.adobe.Reader", "com.apple.logic10", "com.tinyspeck.slackmacgap"] {
            XCTAssertFalse(P.isDeniedBundle(id))
        }
    }
    func testCategories() {
        XCTAssertTrue(P.isDeniedCategory("public.app-category.games"))
        XCTAssertTrue(P.isDeniedCategory("public.app-category.action-games"))
        XCTAssertTrue(P.isDeniedCategory("public.app-category.graphics-design"))
        XCTAssertTrue(P.isDeniedCategory("public.app-category.video"))
        XCTAssertFalse(P.isDeniedCategory("public.app-category.productivity"))
        XCTAssertFalse(P.isDeniedCategory(nil))
    }
    func testFullScreenAndUserLists() {
        let d = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        XCTAssertTrue(P.coversDisplay(window: d, display: d))
        XCTAssertFalse(P.coversDisplay(window: CGRect(x: 0, y: 25, width: 1920, height: 1055), display: d))
        XCTAssertTrue(P.isHardDenied(bundleID: "x.y", category: nil, coversDisplay: true, isBrowser: false))
        XCTAssertFalse(P.isHardDenied(bundleID: "com.apple.Safari", category: nil, coversDisplay: true, isBrowser: true))
        XCTAssertEqual(P.userVerdict(bundleID: "a", always: ["a"], never: ["a"]), .deny)
        XCTAssertEqual(P.userVerdict(bundleID: "a", always: ["a"], never: []), .allow)
        XCTAssertNil(P.userVerdict(bundleID: "a", always: [], never: []))
    }
    func testAXVerdict() {
        typealias N = P.AXNode
        XCTAssertEqual(P.axVerdict(chain: [], complete: false), .allow)
        // Brave's PDF viewer (a web area flagged pdfViewer) denies even though web areas scroll.
        XCTAssertEqual(P.axVerdict(chain: [N(role: "AXGroup"), N(role: "AXWebArea", pdfViewer: true), N(role: "AXWebArea"), N(role: "AXScrollArea"), N(role: "AXWindow")], complete: true), .deny)
        XCTAssertEqual(P.axVerdict(chain: [N(role: "AXGroup"), N(role: "AXWebArea"), N(role: "AXScrollArea"), N(role: "AXWindow")], complete: true), .allow)
        XCTAssertEqual(P.axVerdict(chain: [N(role: "AXButton"), N(role: "AXWebArea"), N(role: "AXWindow")], complete: true), .allow)
        XCTAssertEqual(P.axVerdict(chain: [N(role: "AXStaticText"), N(role: "AXScrollArea"), N(role: "AXWindow")], complete: true), .allow)
        XCTAssertEqual(P.axVerdict(chain: [N(role: "AXButton"), N(role: "AXToolbar"), N(role: "AXWindow")], complete: true), .deny)
        XCTAssertEqual(P.axVerdict(chain: [N(role: "AXSlider"), N(role: "AXGroup")], complete: false), .deny)
        XCTAssertEqual(P.axVerdict(chain: [N(role: "AXRadioButton", subrole: "AXTabButton"), N(role: "AXTabGroup")], complete: false), .deny)
        XCTAssertEqual(P.axVerdict(chain: [N(role: "AXGroup"), N(role: "AXGroup"), N(role: "AXWindow")], complete: true), .deny)
        // Incomplete tree (Electron, timeout): never deny a bare group.
        XCTAssertEqual(P.axVerdict(chain: [N(role: "AXGroup"), N(role: "AXGroup")], complete: false), .allow)
        XCTAssertEqual(P.axVerdict(chain: [N(role: "AXStaticText"), N(role: "AXGroup"), N(role: "AXWindow")], complete: true), .allow)
    }
}
