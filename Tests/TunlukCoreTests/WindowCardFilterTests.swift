import XCTest
@testable import TunlukCore

final class WindowCardFilterTests: XCTestCase {
    private func shell(subrole: String = "AXDialog", title: String? = "", cgTitle: String = "",
                       minimized: Bool? = false, modal: Bool? = false, main: Bool? = false,
                       focused: Bool? = false,
                       children: [WindowCardFilter.Child]? = [.titleBarButton, .titleBarButton,
                                                              .titleBarButton, .staticText("")]) -> Bool {
        WindowCardFilter.isEmptyShell(subrole: subrole, title: title, cgTitle: cgTitle, minimized: minimized,
                                      modal: { modal }, main: { main }, focused: { focused },
                                      children: { children })
    }

    func testEmptyUntitledDialogBesideStandardWindowIsHidden() {
        XCTAssertTrue(shell())
        XCTAssertTrue(WindowCardFilter.hides(emptyShell: true, appHasStandardWindow: true))
    }

    func testOnlyWindowOfAppStays() {
        XCTAssertFalse(WindowCardFilter.hides(emptyShell: true, appHasStandardWindow: false))
    }

    func testGenuineWindowsStay() {
        XCTAssertFalse(shell(subrole: "AXStandardWindow"))
        XCTAssertFalse(shell(title: "Copy"))
        XCTAssertFalse(shell(cgTitle: "Copy"))
        XCTAssertFalse(shell(minimized: true))
        XCTAssertFalse(shell(modal: true))
        XCTAssertFalse(shell(main: true))
        XCTAssertFalse(shell(focused: true))
        XCTAssertFalse(shell(children: [.titleBarButton, .staticText("Version 1")]))
        XCTAssertFalse(shell(children: [.titleBarButton, .other]))
    }

    func testUnreadableAttributesKeepTheWindow() {
        XCTAssertFalse(shell(title: nil))
        XCTAssertFalse(shell(minimized: nil))
        XCTAssertFalse(shell(modal: nil))
        XCTAssertFalse(shell(main: nil))
        XCTAssertFalse(shell(focused: nil))
        XCTAssertFalse(shell(children: nil))
        XCTAssertFalse(shell(children: [.staticText(nil)]))
    }

    func testNormalWindowsCostNoExtraReads() {
        var reads = 0
        _ = WindowCardFilter.isEmptyShell(subrole: "AXStandardWindow", title: "", cgTitle: "", minimized: false,
                                          modal: { reads += 1; return false }, main: { reads += 1; return false },
                                          focused: { reads += 1; return false },
                                          children: { reads += 1; return [] })
        XCTAssertEqual(reads, 0)
    }

    func testMemoryHidesForCGPassesUntilReclassified() {
        let memory = HiddenWindowMemory()
        memory.record(id: 7, pid: 1, hidden: true)
        XCTAssertTrue(memory.hides(id: 7, pid: 1, cgTitle: ""))
        XCTAssertFalse(memory.hides(id: 7, pid: 2, cgTitle: ""))
        XCTAssertFalse(memory.hides(id: 7, pid: 1, cgTitle: "Real"))
        memory.record(id: 7, pid: 1, hidden: false)
        XCTAssertFalse(memory.hides(id: 7, pid: 1, cgTitle: ""))
    }

    func testMemoryIsBoundedAndPruned() {
        let memory = HiddenWindowMemory(limit: 2)
        for id: UInt32 in 1...3 { memory.record(id: id, pid: 1, hidden: true) }
        XCTAssertFalse(memory.hides(id: 1, pid: 1, cgTitle: ""))
        memory.prune(keeping: [3])
        XCTAssertFalse(memory.hides(id: 2, pid: 1, cgTitle: ""))
        XCTAssertTrue(memory.hides(id: 3, pid: 1, cgTitle: ""))
    }
}
