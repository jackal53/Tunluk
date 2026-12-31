import XCTest
@testable import TunlukCore

final class ConfirmedCardTests: XCTestCase {
    private struct Card {
        let id: UInt32
        let undecided: Bool
    }

    private func confirmed(_ cards: [Card]) -> [UInt32] {
        WindowCardFilter.confirmed(cards, undecided: \.undecided).map(\.id)
    }

    func testUnknownHelperCannotDelayOrDisplaceConfirmedCards() {
        let cards = confirmed([Card(id: 9, undecided: false), Card(id: 5, undecided: true),
                               Card(id: 3, undecided: false), Card(id: 1, undecided: false)])
        XCTAssertEqual(cards, [9, 3, 1])
        let key = { (id: UInt32) in WindowIdentity.Key(pid: 11, id: id) }
        let full: [UInt32] = [9, 5, 3, 1]
        for backwards in [true, false] {
            let index = WindowSwitchLogic.initialSelection(count: cards.count, backwards: backwards)!
            var release = PendingSwitch<UInt32>()
            XCTAssertTrue(release.wait(highlighted: cards[index], cards: cards.count, searching: false))
            XCTAssertEqual(release.card(full: full, highlighted: 5, same: ==), cards[index])
            let updated = WindowIdentity.selection(old: cards.map(key), selected: index,
                new: full.map(key), keep: true, steps: 0, backwards: backwards)
            XCTAssertEqual(full[updated], cards[index])
        }
    }

    func testFastReleaseAllowsRealPeerToTakeItsPlaceBeforeFadeEnds() {
        let shown = WindowCardFilter.canChoosePartial(partial: true, searching: false,
            cards: 2, touched: false, elapsed: 0.01)
        XCTAssertFalse(shown)
        var release = PendingSwitch<UInt32>()
        XCTAssertTrue(release.wait(highlighted: 3, cards: 2, searching: false, shown: shown))
        XCTAssertFalse(release.commits(highlighted: nil))
        XCTAssertEqual(release.card(full: [1, 2, 3], highlighted: 2, same: ==), 2)
        XCTAssertTrue(WindowCardFilter.canChoosePartial(partial: true, searching: false,
            cards: 2, touched: true, elapsed: 0.01))
        XCTAssertTrue(WindowCardFilter.canChoosePartial(partial: true, searching: false,
            cards: 2, touched: false, elapsed: 0.2))
    }

    func testLoadingPanelCannotCommitAnUnknownHelper() {
        let cards = confirmed([Card(id: 5, undecided: true)])
        XCTAssertTrue(cards.isEmpty)
        var release = PendingSwitch<UInt32>()
        XCTAssertTrue(release.wait(highlighted: cards.first, cards: cards.count, searching: false))
        XCTAssertFalse(release.commits(highlighted: nil))
        XCTAssertNil(release.card(full: [], highlighted: nil, same: ==))
        XCTAssertEqual(release.card(full: [2, 3], highlighted: 3, same: ==), 3)
    }

    func testSingleConfirmedCardAllowsFullListDefault() {
        let cards = confirmed([Card(id: 1, undecided: false), Card(id: 5, undecided: true)])
        XCTAssertEqual(cards, [1])
        var release = PendingSwitch<UInt32>()
        XCTAssertTrue(release.wait(highlighted: cards.first, cards: cards.count, searching: false))
        XCTAssertEqual(release.card(full: [1, 2], highlighted: 2, same: ==), 2)
    }

    func testExplicitChoiceSurvivesPartialListAndFade() {
        for count in [1, 3] {
            for shown in [true, false] {
                var release = PendingSwitch<UInt32>()
                XCTAssertTrue(release.wait(highlighted: 1, cards: count, searching: false,
                                           shown: shown, explicitChoice: true))
                XCTAssertTrue(release.commits(highlighted: nil))
                XCTAssertEqual(release.card(full: [1, 2, 3], highlighted: 2, same: ==), 1)
            }
        }
    }
}
