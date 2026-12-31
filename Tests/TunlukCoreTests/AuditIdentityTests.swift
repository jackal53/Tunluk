import XCTest
@testable import TunlukCore

final class AuditIdentityTests: XCTestCase {
    private let f = CGRect(x: 100, y: 100, width: 800, height: 600)
    private func server(_ id: UInt32, _ title: String) -> WindowIdentity.Server {
        .init(id: id, title: title, frame: f, onScreen: true)
    }
    private func element(_ title: String) -> WindowIdentity.Element { .init(title: title, frame: f, minimized: false) }

    /// One AX window, two identical server windows (AX list cut short): neither may be picked.
    func testOneElementAgainstTwoIdenticalWindowsStaysUnmatched() {
        XCTAssertEqual(WindowIdentity.match(elements: [element("A")], windows: [server(1, "A"), server(2, "A")]), [nil])
    }

    /// The hit test must not be believed when it names a window with another title.
    func testHitTestWithAnotherTitleIsRejected() {
        XCTAssertNil(WindowIdentity.resolve(target: server(1, "A"), others: [server(1, "A"), server(2, "A")],
                                            elements: [element("B"), element("A")], front: { 0 }))
    }
}
