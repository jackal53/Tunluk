import XCTest
@testable import TunlukCore

/// Guards against added work on the switcher's hot path.
final class PerformanceGuardTests: XCTestCase {
    private func server(_ i: Int, x: CGFloat, title: String = "") -> WindowIdentity.Server {
        .init(id: UInt32(i + 1), title: title, frame: CGRect(x: x, y: 0, width: 800, height: 600), onScreen: true)
    }

    private func seconds(_ body: () -> Void) -> Double {
        let start = Date()
        body()
        return Date().timeIntervalSince(start)
    }

    /// 100 windows of one app, far beyond normal use: matching must stay far below an AX round trip.
    func testMatchingHundredWindowsStaysCheap() {
        let n = 100
        let layouts: [(name: String, step: CGFloat, shift: CGFloat)] = [
            ("stacked", 0, 0), ("cascaded", 100, 1), ("crowded", 3, 2)
        ]
        for layout in layouts {
            let windows = (0..<n).map { server($0, x: CGFloat($0) * layout.step) }
            let elements = (0..<n).map {
                WindowIdentity.Element(title: "", frame: windows[$0].frame.offsetBy(dx: layout.shift, dy: 0), minimized: false)
            }
            var matches: [Int?] = []
            let time = seconds {
                matches = WindowIdentity.match(elements: elements, windows: windows)
                _ = WindowIdentity.absorb(elements: elements, windows: windows)
            }
            print("PERF match \(layout.name): \(time * 1000) ms")
            XCTAssertEqual(matches.count, n)
            XCTAssertLessThan(time, 1.5, layout.name) // debug build bound
        }
    }

    /// The extra Accessibility reads of the helper-window check happen only for candidates.
    func testOrdinaryWindowsCostNoExtraReads() {
        var reads = 0
        func flag() -> Bool? { reads += 1; return false }
        func check(subrole: String, title: String, cgTitle: String, minimized: Bool) {
            _ = WindowCardFilter.isEmptyShell(subrole: subrole, title: title, cgTitle: cgTitle, minimized: minimized,
                                              modal: flag, main: flag, focused: flag,
                                              children: { reads += 1; return [] })
        }
        check(subrole: "AXStandardWindow", title: "", cgTitle: "", minimized: false)
        check(subrole: "AXDialog", title: "Save", cgTitle: "", minimized: false)
        check(subrole: "AXDialog", title: "", cgTitle: "Save", minimized: false)
        check(subrole: "AXDialog", title: "", cgTitle: "", minimized: true)
        XCTAssertEqual(reads, 0)
    }

    /// Hidden-helper memory must not grow with the session.
    func testHiddenWindowMemoryIsBounded() {
        let memory = HiddenWindowMemory(limit: 64)
        for id in 0..<1000 { memory.record(id: UInt32(id), pid: 1, hidden: true) }
        XCTAssertEqual((0..<1000).filter { memory.hides(id: UInt32($0), pid: 1, cgTitle: "") }.count, 64)
    }
}
