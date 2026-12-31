import XCTest
@testable import TunlukCore

/// A neighbour app that stops answering must not be written to on every drag step.
final class LinkedResizeHangTests: XCTestCase {
    private final class Writer: WindowWriting {
        var position = WriteResult.applied
        var size = WriteResult.applied
        private(set) var positionWrites = 0
        private(set) var sizeWrites = 0
        var writes: Int { positionWrites + sizeWrites }
        func setPosition(_ p: CGPoint) -> Bool { writePosition(p) == .applied }
        func setSize(_ s: CGSize) -> Bool { writeSize(s) == .applied }
        func writePosition(_: CGPoint) -> WriteResult { positionWrites += 1; return position }
        func writeSize(_: CGSize) -> WriteResult { sizeWrites += 1; return size }
    }

    private struct Neighbor: LinkedNeighbor {
        let window = Writer()
        let pid: Int32
        var last = CGRect(x: 500, y: 0, width: 500, height: 400)
        var loss: NeighborLoss?
    }

    private func frame(_ step: Int) -> CGRect {
        CGRect(x: 500 + CGFloat(step) * 2, y: 0, width: 500 - CGFloat(step) * 2, height: 400)
    }

    private func drag(_ neighbors: [Neighbor], steps: Int = 60) -> [Neighbor] {
        (1...steps).reduce(neighbors) { list, step in LinkedResizeStep.apply(list) { _ in frame(step) } }
    }

    func testHungNeighbourGetsOneWriteInAWholeDrag() {
        let hung = Neighbor(pid: 7)
        hung.window.position = .unresponsive
        let after = drag([hung])
        XCTAssertEqual(hung.window.writes, 1)
        XCTAssertEqual(after[0].last, hung.last)
        XCTAssertEqual(after[0].loss, .unresponsive(late: CGRect(origin: frame(1).origin, size: hung.last.size)))
    }

    func testTimeoutOnSizeKeepsTheAppliedPositionOnly() {
        let hung = Neighbor(pid: 7)
        hung.window.size = .unresponsive
        let after = drag([hung])
        XCTAssertEqual(hung.window.writes, 2)
        XCTAssertEqual(after[0].last, CGRect(origin: frame(1).origin, size: hung.last.size))
    }

    func testSecondWindowOfTheSameProcessIsLeftAloneAndOthersKeepFollowing() {
        let first = Neighbor(pid: 7), second = Neighbor(pid: 7), healthy = Neighbor(pid: 8)
        first.window.position = .unresponsive
        let after = drag([first, second, healthy])
        XCTAssertEqual(second.window.writes, 0)
        XCTAssertEqual(healthy.window.writes, 120)
        XCTAssertEqual(after[2].last, frame(60))
    }

    func testEarlierWindowOfTheSameProcessIsDroppedToo() {
        let first = Neighbor(pid: 7), second = Neighbor(pid: 7)
        second.window.position = .unresponsive
        _ = drag([first, second])
        XCTAssertEqual(first.window.writes, 2)
        XCTAssertEqual(second.window.writes, 1)
    }

    func testRefusalIsStillRetriedOnEveryStep() {
        let fixed = Neighbor(pid: 7)
        fixed.window.size = .refused
        let after = drag([fixed])
        XCTAssertEqual(fixed.window.sizeWrites, 60)
        XCTAssertNil(after[0].loss)
        XCTAssertEqual(after[0].last, CGRect(origin: frame(60).origin, size: fixed.last.size))
    }

    func testVanishedElementDropsOnlyThatWindow() {
        let gone = Neighbor(pid: 7), sibling = Neighbor(pid: 7)
        gone.window.position = .gone
        _ = drag([gone, sibling])
        XCTAssertEqual(gone.window.writes, 1)
        XCTAssertEqual(sibling.window.writes, 120)
    }

    func testOneStepWaitsForAtMostTwoStuckProcesses() {
        let stuck = (1...4).map { Neighbor(pid: $0) }
        stuck.forEach { $0.window.position = .unresponsive }
        let after = LinkedResizeStep.apply(stuck) { _ in frame(1) }
        XCTAssertEqual(stuck.map { $0.window.writes }, [1, 1, 0, 0])
        _ = LinkedResizeStep.apply(after) { _ in frame(2) }
        XCTAssertEqual(stuck.map { $0.window.writes }, [1, 1, 1, 1])
    }

    func testEndOfDragDoesNotAskAStuckAppAndRemembersWhatIsOnScreen() {
        var lost = Neighbor(pid: 7)
        lost.loss = .unresponsive(late: .zero)
        let sibling = Neighbor(pid: 7), silent = Neighbor(pid: 8), silentSibling = Neighbor(pid: 8)
        let healthy = Neighbor(pid: 9)
        let server = CGRect(x: 1, y: 2, width: 3, height: 4), read = CGRect(x: 5, y: 6, width: 7, height: 8)
        var asked: [Int32] = []
        let out = LinkedResizeStep.settle([lost, sibling, silent, silentSibling, healthy], server: { _ in server }) {
            asked.append($0.pid)
            return $0.pid == 8 ? (nil, .unresponsive) : (read, .applied)
        }
        XCTAssertEqual(asked, [8, 9])
        XCTAssertEqual(out.frames.map { $0.1 }, [server, server, server, server, read])
        XCTAssertEqual(out.unresponsive, [7, 8])
    }

    func testClosedWindowDoesNotMarkItsAppAsStuck() {
        let closed = Neighbor(pid: 7), sibling = Neighbor(pid: 7)
        closed.window.position = .gone
        let after = drag([closed, sibling], steps: 1)
        var asked = 0
        let out = LinkedResizeStep.settle(after, server: { $0.window === closed.window ? nil : $0.last }) {
            asked += 1
            return ($0.last, .applied)
        }
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(out.unresponsive, [])
    }

    func testRecordFollowsAWriteThatLandsLate() {
        let recorded = CGRect(x: 0, y: 0, width: 500, height: 400), late = CGRect(x: 0, y: 0, width: 440, height: 400)
        func adopts(_ server: CGRect, _ stored: CGRect) -> Bool {
            LinkedResizeStep.adoptsLateWrite(server: server, stored: stored, recorded: recorded, late: late)
        }
        XCTAssertTrue(adopts(late, recorded))
        XCTAssertFalse(adopts(recorded, recorded))                              // not landed yet
        XCTAssertFalse(adopts(recorded.offsetBy(dx: 90, dy: 0), recorded))      // moved by the user
        XCTAssertFalse(adopts(late, recorded.offsetBy(dx: 1, dy: 0)))           // snapped again meanwhile
    }

    func testPlacementGivesUpOnlyAfterTwoUnansweredPassesInARow() {
        var stall = StallCounter()
        XCTAssertEqual([true, false, true, true].map { stall.giveUp(unanswered: $0) }, [false, false, false, true])
    }

    func testAccessibilityErrorCodes() {
        XCTAssertEqual(WriteResult(axCode: 0), .applied)
        XCTAssertEqual(WriteResult(axCode: -25204), .unresponsive)
        XCTAssertEqual(WriteResult(axCode: -25202), .gone)
        XCTAssertEqual(WriteResult(axCode: -25200), .refused)
    }
}
