import XCTest
@testable import TunlukCore

final class WindowIdentityTests: XCTestCase {
    private typealias Server = WindowIdentity.Server
    private typealias Element = WindowIdentity.Element
    private typealias Key = WindowIdentity.Key
    private let frame = CGRect(x: 60, y: 90, width: 360, height: 268)

    private func cg(_ id: UInt32, _ title: String, _ onScreen: Bool = true, _ f: CGRect? = nil) -> Server {
        Server(id: id, title: title, frame: f ?? frame, onScreen: onScreen)
    }
    private func ax(_ title: String, min: Bool = false, _ f: CGRect? = nil) -> Element {
        Element(title: title, frame: f ?? frame, minimized: min)
    }
    private func ids(_ elements: [Element], _ windows: [Server]) -> [UInt32?] {
        WindowIdentity.match(elements: elements, windows: windows).map { $0.map { windows[$0].id } }
    }

    // MARK: match

    func testTitlesDecideBetweenIdenticalFramesInAnyOrder() {
        let windows = [cg(1, "AAA"), cg(2, "BBB")]
        XCTAssertEqual(ids([ax("AAA"), ax("BBB")], windows), [1, 2])
        XCTAssertEqual(ids([ax("BBB"), ax("AAA")], windows), [2, 1])
        XCTAssertEqual(ids([ax("BBB"), ax("AAA")], windows.reversed()), [2, 1])
    }

    func testMinimizedWindowNeverTakesOnScreenID() {
        // Old logic preferred on-screen candidates and gave the minimized BBB the id of AAA.
        XCTAssertEqual(ids([ax("BBB", min: true)], [cg(1, "AAA"), cg(2, "BBB", false)]), [2])
        XCTAssertEqual(ids([ax("", min: true)], [cg(1, "")]), [nil])
        for order in [false, true] {
            let e = [ax("AAA"), ax("AAA", min: true)], w = [cg(1, "AAA"), cg(2, "AAA", false)]
            XCTAssertEqual(ids(order ? e.reversed() : e, w), order ? [2, 1] : [1, 2])
        }
    }

    func testMismatchingTitleLosesToAMatchingOne() {
        // 50 point penalty is below the 60 point limit: the old logic accepted "AAA" for "BBB".
        XCTAssertEqual(ids([ax("BBB")], [cg(1, "AAA"), cg(2, "BBB", false)]), [2])
        XCTAssertEqual(ids([ax("BBB")], [cg(1, "AAA"), cg(2, "BBB", true, frame.offsetBy(dx: 500, dy: 0))]), [nil])
        // Without any title match a lagging title is still accepted.
        XCTAssertEqual(ids([ax("new title")], [cg(1, "old title")]), [1])
    }

    func testEqualOrAbsentTitlesStayUnmatched() {
        for title in ["", "AAA"] {
            XCTAssertEqual(ids([ax(title), ax(title)], [cg(1, title), cg(2, title)]), [nil, nil])
            XCTAssertEqual(ids([ax(title), ax(title)], [cg(1, title)]), [nil, nil])
        }
    }

    func testCascadedUntitledWindowsMatchByDistance() {
        let second = frame.offsetBy(dx: 20, dy: 20)
        XCTAssertEqual(ids([ax("", second), ax("")], [cg(1, ""), cg(2, "", true, second)]), [2, 1])
    }

    func testOnScreenWindowIsPreferredOverOffScreenTwin() {
        XCTAssertEqual(ids([ax("AAA")], [cg(1, "AAA", false), cg(2, "AAA")]), [2])
    }

    func testAbsorbGivesEachUnmatchedWindowOneTwin() {
        let windows = [cg(1, ""), cg(2, "")]
        XCTAssertEqual(WindowIdentity.absorb(elements: [ax("AAA"), ax("BBB")], windows: windows), [0, 1])
        // A window of another Space is not swallowed by an untitled minimized one.
        XCTAssertEqual(WindowIdentity.absorb(elements: [ax("", min: true)], windows: [cg(3, "", false)]), [nil])
    }

    // MARK: resolve

    private func resolve(_ target: Server, _ others: [Server], _ elements: [Element]) -> String? {
        WindowIdentity.resolve(target: target, others: others, elements: elements).map { elements[$0].title }
    }

    func testBackWindowWithSameFrameResolvesByTitle() {
        let windows = [cg(1, "AAA"), cg(2, "BBB")]
        for elements in [[ax("AAA"), ax("BBB")], [ax("BBB"), ax("AAA")]] {
            XCTAssertEqual(resolve(windows[1], windows, elements), "BBB")   // old geometry: AAA
        }
    }

    func testAmbiguousTargetsAreRefusedWithoutProof() {
        for title in ["", "AAA"] {
            let windows = [cg(1, title), cg(2, title)]
            XCTAssertNil(resolve(windows[1], windows, [ax(title), ax(title)]))   // no hit test
            XCTAssertNil(resolve(windows[1], windows, [ax(title)]))
        }
    }

    func testOtherSpaceWindowIsNeverResolvedToACurrentSpaceTwin() {
        XCTAssertNil(resolve(cg(2, "BBB", false), [cg(1, "AAA")], [ax("AAA")]))
        XCTAssertNil(resolve(cg(2, "", false), [], [ax("")]))
    }

    func testTargetMissingFromAXIsNotReplacedBySibling() {
        XCTAssertNil(resolve(cg(2, "BBB"), [cg(1, "AAA")], [ax("AAA")]))
        XCTAssertNil(resolve(cg(2, "BBB"), [], [ax("AAA", min: true)]))
        XCTAssertNil(resolve(cg(2, "BBB"), [], []))   // closed or hidden
    }

    func testSingleCandidateResolvesDespiteTitleChangeOrNoTitle() {
        XCTAssertEqual(resolve(cg(1, "old"), [], [ax("new")]), "new")
        XCTAssertEqual(resolve(cg(1, ""), [], [ax("AAA")]), "AAA")
        // A helper surface on the same frame does not block an exact title.
        XCTAssertEqual(resolve(cg(1, "AAA"), [cg(9, "")], [ax("AAA")]), "AAA")
    }

    private func index(_ target: Server, _ group: [Server], _ elements: [Element], hit: Int?,
                       ghosts: Set<UInt32> = []) -> Int? {
        WindowIdentity.resolve(target: target, others: group, elements: elements, ghosts: ghosts) { hit }
    }

    func testTwoLookAlikesPairByElimination() {
        // Empty server titles are what a user without Screen Recording gets.
        for (server, element) in [("", "AAA"), ("", ""), ("AAA", "AAA")] {
            let windows = [cg(1, server), cg(2, server)], elements = [ax(element), ax(element)]
            for hit in 0...1 {
                XCTAssertEqual(index(windows[0], windows, elements, hit: hit), hit)
                XCTAssertEqual(index(windows[1], windows, elements, hit: hit), 1 - hit)   // back window
            }
            XCTAssertNil(index(windows[1], windows, elements, hit: nil))
        }
    }

    func testEliminationStopsWhenNotForced() {
        let two = [cg(1, ""), cg(2, "")], three = two + [cg(3, "")]
        XCTAssertEqual(index(three[0], three, [ax(""), ax(""), ax("")], hit: 2), 2)
        XCTAssertNil(index(three[1], three, [ax(""), ax(""), ax("")], hit: 0))
        XCTAssertNil(index(three[2], three, [ax(""), ax(""), ax("")], hit: 0))
        XCTAssertNil(index(two[1], two, [ax("")], hit: 0))                        // counts differ
        XCTAssertNil(index(two[1], two, [ax(""), ax(""), ax("")], hit: 0))
        XCTAssertNil(index(two[1], two, [ax(""), ax("", min: true)], hit: 0))
        XCTAssertNil(index(two[1], two, [ax(""), ax("")], hit: 0, ghosts: [2]))
        XCTAssertNil(index(two[1], two, [ax(""), ax("")], hit: 7))                // hit something else
    }

    func testTitlesPlusFrontCanProveTheThird() {
        let windows = [cg(1, "A"), cg(2, "A"), cg(3, "C")]
        let elements = [ax("C"), ax("A"), ax("A")]
        XCTAssertEqual(index(windows[1], windows, elements, hit: 2), 1)
        XCTAssertNil(index(windows[1], windows, elements, hit: 0))                // contradicts the titles
    }

    func testWindowWithoutSubroleCountsButIsNeverChosen() {
        let unknown = Element(title: "BBB", frame: frame, minimized: false, opaque: true)
        let far = Element(title: "BBB", frame: frame.offsetBy(dx: 500, dy: 0), minimized: false, opaque: true)
        // It no longer blocks its siblings...
        XCTAssertEqual(resolve(cg(1, "AAA"), [cg(1, "AAA")], [ax("AAA"), far]), "AAA")
        // ...but still makes a look-alike ambiguous, and is never the answer.
        XCTAssertNil(resolve(cg(1, ""), [cg(1, "")], [ax("AAA"), unknown]))
        XCTAssertNil(resolve(cg(2, "BBB"), [cg(2, "BBB")], [unknown]))
        XCTAssertEqual(ids([ax("", min: false), Element(title: "", frame: frame, minimized: false, opaque: true)],
                           [cg(1, "")]), [nil, nil])
    }

    func testActivationDecisionForEveryRow() {
        func decide(onScreen: Bool = true, resolved: Int? = nil, readable: Bool = true, windows: Int = 2,
                    frontmost: Bool = false) -> WindowIdentity.Activation {
            WindowIdentity.activation(onScreen: onScreen, resolved: resolved, listReadable: readable,
                                      onScreenWindows: windows, appIsFrontmost: frontmost)
        }
        XCTAssertEqual(decide(onScreen: false), .appLevel)            // another Space
        XCTAssertEqual(decide(resolved: 1), .raise(1))
        XCTAssertEqual(decide(resolved: 0, windows: 1), .raise(0))
        XCTAssertEqual(decide(readable: false), .appLevel)            // no AX, hung app
        XCTAssertEqual(decide(windows: 1), .appLevel)                 // no sibling to get wrong
        XCTAssertEqual(decide(windows: 0), .appLevel)
        XCTAssertEqual(decide(windows: 1, frontmost: true), .appLevel)
        XCTAssertEqual(decide(), .front)                              // ambiguous, from another app
        XCTAssertEqual(decide(frontmost: true), .nothing)             // ambiguous, already there
    }

    // MARK: full-list completion, ghosts, pending release

    private func complete(_ windows: [Server], _ elements: [Element], hit: Int?,
                          ghosts: Set<UInt32> = []) -> [UInt32?] {
        WindowIdentity.completing(WindowIdentity.match(elements: elements, windows: windows), elements: elements,
                                  windows: windows, ghosts: ghosts) { _ in hit }.map { $0.map { windows[$0].id } }
    }

    func testLookAlikesGetRealIDsOnlyWithProof() {
        let two = [cg(1, "A"), cg(2, "A")], same = [ax("A"), ax("A")]
        XCTAssertEqual(complete(two, same, hit: 0), [1, 2])
        XCTAssertEqual(complete(two, same, hit: 1), [2, 1])
        XCTAssertEqual(complete(two, same, hit: nil), [nil, nil])
        XCTAssertEqual(complete(two, same, hit: 0, ghosts: [2]), [1, nil])
        XCTAssertEqual(complete(two + [cg(3, "A")], same + [ax("A")], hit: 2), [nil, nil, 1])
        // No hit test and no new match without a group of look-alikes.
        let refused = WindowIdentity.completing([nil], elements: [ax("B")], windows: [cg(1, "A")], ghosts: []) { _ in
            XCTFail("no hit test without look-alikes"); return 0
        }
        XCTAssertEqual(refused, [nil])
    }

    func testDecisionNeverFallsBackToAnElement() {
        let windows = [cg(1, ""), cg(2, ""), cg(3, "")], elements = [ax(""), ax(""), ax("")]
        func decide(_ target: Server?, _ others: [Server], _ e: [Element], expired: Bool = false,
                    ghosts: Set<UInt32> = []) -> WindowIdentity.Activation {
            WindowIdentity.decide(target: target, others: others, elements: e, ghosts: ghosts,
                                  appIsFrontmost: false, front: { 0 }, expired: { expired })
        }
        XCTAssertEqual(decide(windows[0], windows, elements), .raise(0))
        XCTAssertEqual(decide(windows[2], windows, elements), .front)
        XCTAssertEqual(decide(windows[0], windows, elements, expired: true), .front)
        XCTAssertEqual(decide(nil, windows, elements), .appLevel)
        XCTAssertEqual(decide(windows[0], windows, []), .appLevel)
        XCTAssertEqual(decide(windows[1], Array(windows.prefix(2)), [ax("", min: true), ax("", min: true)],
                              ghosts: [1]), .appLevel)
    }

    func testRememberedEmptyHelperGetsNoCardUntilForgotten() {
        let memory = HiddenWindowMemory()
        func shows(_ title: String = "") -> Bool {
            WindowIdentity.showsCard(id: 7, pid: 1, title: title, memory: memory)
        }
        XCTAssertTrue(shows())
        memory.record(id: 7, pid: 1, hidden: true)
        XCTAssertFalse(shows())
        XCTAssertTrue(shows("now titled"))
        memory.record(id: 7, pid: 1, hidden: false)
        XCTAssertTrue(shows())
    }

    func testPendingReleaseKeepsTheChosenWindow() {
        var pending = PendingSwitch<Int>()
        XCTAssertFalse(pending.isCancelKey(53))
        XCTAssertTrue(pending.wait(highlighted: 2, cards: 3, searching: false))
        XCTAssertFalse(pending.wait(highlighted: 9, cards: 3, searching: false))
        XCTAssertTrue(pending.isCancelKey(53))
        XCTAssertFalse(pending.isCancelKey(36))
        XCTAssertTrue(pending.commits(highlighted: nil))
        let same = { (a: Int, b: Int) in a % 10 == b % 10 }
        XCTAssertEqual(pending.card(full: [1, 12], highlighted: 1, same: same), 12)   // identity, not index
        XCTAssertEqual(pending.card(full: [1, 3], highlighted: 1, same: same), 2)     // lost: original card
    }

    func testSingleProvisionalCardIsNoChoiceExceptInSearch() {
        var one = PendingSwitch<Int>(), search = PendingSwitch<Int>()
        XCTAssertTrue(one.wait(highlighted: 1, cards: 1, searching: false))
        XCTAssertFalse(one.commits(highlighted: nil))
        XCTAssertEqual(one.card(full: [1, 2], highlighted: 2, same: ==), 2)
        XCTAssertTrue(search.wait(highlighted: 1, cards: 1, searching: true))
        XCTAssertEqual(search.card(full: [1, 2], highlighted: 2, same: ==), 1)
    }

    func testFadeInGuard() {
        XCTAssertFalse(WindowIdentity.keepsHighlight(cards: 3, touched: false, elapsed: 0.01))
        XCTAssertTrue(WindowIdentity.keepsHighlight(cards: 3, touched: false, elapsed: 0.2))
        XCTAssertTrue(WindowIdentity.keepsHighlight(cards: 3, touched: true, elapsed: 0))
        XCTAssertFalse(WindowIdentity.keepsHighlight(cards: 1, touched: true, elapsed: 1))
    }

    func testLostHighlightStaysWithTheSameApp() {
        let other = Key(pid: 2, id: 8), twin = Key(pid: 1, id: 0xF0000001, frame: frame)
        XCTAssertEqual(select([Key(pid: 1, id: 1, frame: frame), Key(pid: 1, id: 2, frame: frame)], 1,
                              [twin, other, other], keep: true), 0)
    }

    /// The rules only help while the app calls them.
    func testAppUsesTheseRules() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ name: String) throws -> String {
            try String(contentsOf: URL(fileURLWithPath: root.appendingPathComponent("Sources/Tunluk/\(name).swift").path), encoding: .utf8)
        }
        func count(_ needle: String, in text: String) -> Int { text.components(separatedBy: needle).count - 1 }
        let catalog = try source("WindowSwitcherWindows"), switcher = try source("WindowSwitcher")
        XCTAssertFalse(switcher.contains("adoptHeld()"))
        XCTAssertTrue(switcher.contains("self.pending.commits(highlighted: shown ? now : nil)"))
        XCTAssertEqual(count("WindowIdentity.showsCard(", in: catalog), 2)
        for line in ["result.removeAll { hiddenIDs.contains($0.id) }", "WindowIdentity.completing(",
                     "WindowIdentity.decide(", "if case .raise(let i) = action { return (action, found[i].0, []) }",
                     "let trial = verifiedRaise(window, candidates: candidates, began: began,",
                     "WindowIdentity.afterTrial(trial.outcome", "plan.restore { _ = raise(candidates[i]) }",
                     "WindowIdentity.interchangeable(", "hiddenShells.judge(", "hiddenShells.isUndecided(",
                     "WindowIdentity.interruption(", "if let stop = interrupted() { return (stop, nil) }\n            switch step", "!$0.1.minimized && !$0.1.opaque"] {
            XCTAssertEqual(count(line, in: catalog), 1, line)
        }
        for line in ["pending.wait(", "pending.card(", "pending.isCancelKey(", "WindowIdentity.keepsHighlight(",
                     "WindowCardFilter.confirmed(provisional, undecided: \\.undecided)",
                     "elapsed: self.openedAt.map", "openedAt = nil", "self.resizePanel()"] {
            XCTAssertEqual(count(line, in: switcher), 1, line)
        }
    }

    // MARK: interchangeable windows and verified raise

    private func cards(_ elements: [Element], _ windows: [Server], matches: [Int?]? = nil) -> [Int: Int] {
        WindowIdentity.interchangeable(matches ?? WindowIdentity.match(elements: elements, windows: windows),
                                       elements: elements, windows: windows)
    }

    func testThreeLookAlikesEachGetTheirOwnWindow() {
        for title in ["", "A"] {
            let windows = [cg(1, title), cg(2, title), cg(3, title)]
            XCTAssertEqual(cards([ax("A"), ax("A"), ax("A")], windows), [0: 0, 1: 1, 2: 2])
        }
        // The proven front one keeps its element.
        XCTAssertEqual(cards([ax("A"), ax("A"), ax("A")], [cg(1, ""), cg(2, ""), cg(3, "")], matches: [nil, 0, nil]),
                       [0: 1, 2: 2])
    }

    func testNoInterchangeableCardsWhenSomethingDiffers() {
        let two = [cg(1, ""), cg(2, "")]
        XCTAssertEqual(cards([ax("A"), ax("B")], two), [:])            // AX titles still tell them apart
        XCTAssertEqual(cards([ax("A"), ax("A"), ax("A")], two), [:])   // counts differ
        XCTAssertEqual(cards([ax("A")], [cg(1, "")], matches: [nil]), [:])
        XCTAssertEqual(cards([ax("A"), ax("A", min: true)], two, matches: [nil, nil]), [:])
        XCTAssertEqual(cards([ax("A"), ax("A")], [cg(1, "B"), cg(2, "B")], matches: [nil, nil]), [:])
        XCTAssertEqual(cards([ax("A"), ax("A")], [cg(1, "", false), cg(2, "")], matches: [nil, nil]), [:])
    }

    func testRaiseOrderStartsAtTheLikelyOneAndSkipsTheProvenFront() {
        XCTAssertEqual(WindowIdentity.raiseOrder(count: 4, depth: 2, front: nil), [2, 0, 1, 3])
        XCTAssertEqual(WindowIdentity.raiseOrder(count: 4, depth: 2, front: 0), [2, 1, 3])
        XCTAssertEqual(WindowIdentity.raiseOrder(count: 3, depth: 0, front: 0), [0, 1, 2])
        XCTAssertEqual(WindowIdentity.raiseOrder(count: 9, depth: 8, front: nil), [8, 0, 1, 2, 3, 4])
    }

    /// A fake app. `ids[i]` is the window behind candidate i, `front` the app's windows front
    /// to back. Raises land after `delay` waits of 50 ms; an ignoring app never moves.
    private func drive(_ ids: [UInt32], front: [UInt32], target: UInt32, ignores: Bool = false,
                       hit: Bool = true, delay: Int = 0, background: Bool = false, retry: Bool = false)
        -> (result: VerifiedRaise.Step, raises: Int, front: UInt32?, right: Bool, plan: VerifiedRaise) {
        var order = front, raises = 0, tick = 0
        var landing: [(at: Int, id: UInt32)] = []
        func land() {
            for item in landing where item.at <= tick {
                order.removeAll { $0 == item.id }; order.insert(item.id, at: 0)
            }
            landing.removeAll { $0.at <= tick }
        }
        func wait(_ ticks: Int) -> UInt32? {
            let before = order
            for _ in 0..<ticks {
                land()
                if let id = VerifiedRaise.moved(before: before, after: order, group: Set(ids)) { return id }
                tick += 1
            }
            return nil
        }
        let frontAlike = front.first(where: ids.contains)
        let element = hit ? frontAlike.flatMap { ids.firstIndex(of: $0) } : nil
        let depth = front.filter(ids.contains).firstIndex(of: target) ?? 0
        var plan = VerifiedRaise(target: target, order: WindowIdentity.raiseOrder(count: ids.count, depth: depth, front: element),
                                 front: frontAlike, frontElement: element, inFront: front.first == target,
                                 background: background, doubtful: retry)
        var oldest: Int? = retry ? 0 : nil
        var step = plan.next(moved: nil)
        loop: while raises < 20 {
            switch step {
            case .raise(let i):
                raises += 1
                if !ignores { landing.append((tick + delay, ids[i])) }
                let asked = tick, id = wait(4)
                if id == nil { oldest = oldest ?? asked }
                step = plan.next(moved: id)
            case .confirm:
                let id = wait(max(4, tick - (oldest ?? tick) + 1))
                if id != nil { oldest = nil }
                step = plan.next(moved: id)
            case .done, .giveUp: break loop
            }
        }
        if step == .giveUp, let i = plan.restore { landing.append((tick, ids[i])) }
        tick += 100; land()
        let right: Bool
        if case .done(let i) = step { right = ids[i] == target } else { right = false }
        return (step, raises, order.first, right, plan)
    }

    private func permutations(_ list: [UInt32]) -> [[UInt32]] {
        list.isEmpty ? [[]] : list.flatMap { x in permutations(list.filter { $0 != x }).map { [x] + $0 } }
    }

    /// Every order, prompt or late, with or without a hit test: never a wrong window.
    func testVerifiedRaiseEndsOnTheChosenWindow() {
        for ids in permutations([1, 2, 3, 4]) {
            for front in permutations([1, 2, 3, 4]) {
                for target in ids where front.first != target {
                    for hit in [true, false] {
                        for delay in 0...7 {
                            let run = drive(ids, front: front, target: target, hit: hit, delay: delay)
                            if delay > 3 {   // later than any wait: may give up, must not claim
                                if case .done = run.result { XCTAssertTrue(run.right, "\(ids) \(front) \(target) \(delay)") }
                                continue
                            }
                            XCTAssertTrue(run.right, "\(ids) \(front) \(target) hit \(hit) delay \(delay)")
                            XCTAssertEqual(run.front, target)
                        }
                    }
                }
            }
        }
    }

    func testCoveredLookAlikeIsRaisedOverTheOtherWindow() {
        // 9 is another window of the app, above all look-alikes.
        for hit in [true, false] {
            for target in [1, 2, 3] as [UInt32] {
                let run = drive([1, 2, 3], front: [9, 1, 2, 3], target: target, hit: hit)
                XCTAssertTrue(run.right)
                XCTAssertEqual(run.front, target)
            }
        }
    }

    func testWindowAlreadyInFrontIsNeverDisturbed() {
        for target in [1, 2] as [UInt32] {
            let run = drive([1, 2], front: target == 1 ? [1, 2] : [2, 1], target: target)
            XCTAssertEqual(run.raises, 0)
            XCTAssertEqual(run.result, .giveUp)
            XCTAssertFalse(run.plan.ignored)
            XCTAssertEqual(run.front, target)
        }
    }

    func testBackgroundAppThatIgnoresRaisesIsLeftEarlyAndRetriedOnceActive() {
        let run = drive([1, 2, 3, 4], front: [1, 2, 3, 4], target: 4, ignores: true, background: true)
        XCTAssertEqual(run.result, .giveUp)
        XCTAssertEqual(run.raises, 1)
        XCTAssertTrue(run.plan.ignored)
        XCTAssertEqual(drive([1, 2, 3, 4], front: [1, 2, 3, 4], target: 4, ignores: true, hit: false, background: true).raises, 2)
        XCTAssertNil(run.plan.restore)
        XCTAssertEqual(WindowIdentity.afterTrial(.ignored, appIsFrontmost: false), .bringForwardAndRetry)
        XCTAssertEqual(WindowIdentity.afterTrial(.ignored, appIsFrontmost: true), .nothing)
        XCTAssertTrue(drive([1, 2, 3, 4], front: [1, 2, 3, 4], target: 4, retry: true).right)
    }

    func testBackgroundAppThatHonoursOnlySomeRaisesIsRetriedOnceActive() {
        // Candidate 0 comes up, candidate 1 (the chosen window) does not.
        var plan = VerifiedRaise(target: 2, order: [0, 1], front: 9, frontElement: nil, inFront: false, background: true)
        XCTAssertEqual(plan.next(moved: nil), .raise(0))
        XCTAssertEqual(plan.next(moved: 1), .raise(1))
        XCTAssertEqual(plan.next(moved: nil), .giveUp)
        XCTAssertTrue(plan.ignored)
        // An active app gets the unanswered one once more, then the trial ends.
        plan = VerifiedRaise(target: 2, order: [0, 1], front: 9, frontElement: nil, inFront: false, background: false)
        XCTAssertEqual(plan.next(moved: nil), .raise(0))
        XCTAssertEqual(plan.next(moved: 1), .raise(1))
        XCTAssertEqual(plan.next(moved: nil), .raise(1))
        XCTAssertEqual(plan.next(moved: nil), .giveUp)
    }

    func testRestoreUsesOnlyWhatWasProven() {
        // The hit test named candidate 0 for window 1; the chosen window never comes up.
        var plan = VerifiedRaise(target: 9, order: [1, 2], front: 1, frontElement: 0, inFront: false, background: false)
        _ = plan.next(moved: nil)
        XCTAssertNil(plan.restore)            // nothing moved yet
        XCTAssertEqual(plan.next(moved: 2), .raise(2))
        XCTAssertEqual(plan.next(moved: 3), .giveUp)
        XCTAssertEqual(plan.restore, 0)
        XCTAssertFalse(plan.ignored)
        // Under doubt a move may belong to an earlier raise: nothing is learned from it.
        plan = VerifiedRaise(target: 9, order: [0, 1], front: 2, frontElement: nil, inFront: false, background: false, doubtful: true)
        _ = plan.next(moved: nil)
        _ = plan.next(moved: 1)
        _ = plan.next(moved: 2)
        XCTAssertNil(plan.restore)
        // A match under doubt is confirmed; without doubt it is not.
        plan = VerifiedRaise(target: 1, order: [0], front: 2, frontElement: nil, inFront: false, background: false, doubtful: true)
        _ = plan.next(moved: nil)
        XCTAssertEqual(plan.next(moved: 1), .confirm)
        XCTAssertEqual(plan.next(moved: nil), .done(0))
    }

    func testRaiseOrderTriesTheHitFirstForACoveredFrontLookAlike() {
        XCTAssertEqual(WindowIdentity.raiseOrder(count: 3, depth: 0, front: 2), [2, 0, 1])
        XCTAssertEqual(WindowIdentity.raiseOrder(count: 3, depth: 0, front: nil), [0, 1, 2])
    }

    func testGivingUpPutsTheOriginalFrontBack() {
        // The chosen window (9) is among no candidate.
        XCTAssertEqual(drive([1, 2, 3], front: [2, 1, 3, 9], target: 9).front, 2)
    }

    func testPartialReorderBehindFrontPeerCannotConfirmRaise() {
        let group: Set<UInt32> = [1, 2, 3]
        var plan = VerifiedRaise(target: 3, order: [0], front: 1, frontElement: nil,
                                 inFront: false, background: false)
        XCTAssertEqual(plan.next(moved: nil), .raise(0))
        let partial = VerifiedRaise.moved(before: [1, 2, 3], after: [1, 3, 2], group: group)
        XCTAssertNil(partial)
        XCTAssertEqual(plan.next(moved: partial), .giveUp)
        XCTAssertNil(VerifiedRaise.moved(before: [8, 1, 2, 3], after: [8, 1, 3, 2], group: group))
        XCTAssertEqual(VerifiedRaise.moved(before: [8, 1, 3, 2], after: [8, 3, 1, 2], group: group), 3)
    }

    func testMovedNamesOnlyALookAlikeThatPassedAnotherWindow() {
        let group: Set<UInt32> = [1, 2, 3]
        XCTAssertNil(VerifiedRaise.moved(before: [1, 2, 3], after: [1, 2, 3], group: group))
        XCTAssertEqual(VerifiedRaise.moved(before: [1, 2, 3], after: [3, 1, 2], group: group), 3)
        XCTAssertEqual(VerifiedRaise.moved(before: [9, 1, 2], after: [1, 9, 2], group: group), 1)   // was covered
        XCTAssertEqual(VerifiedRaise.moved(before: [8, 1, 2], after: [8, 2, 1], group: group), 2)   // child window on top
        XCTAssertNil(VerifiedRaise.moved(before: [1, 2, 3], after: [2, 3], group: group))           // one closed
        XCTAssertNil(VerifiedRaise.moved(before: [1, 2], after: [7, 1, 2], group: group))           // one opened
        XCTAssertEqual(VerifiedRaise.moved(before: [1, 2, 3], after: [2, 3, 1], group: group), 2)   // two landed
    }

    func testLookAlikesPairOnlyInEqualNumbers() {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let elements = [WindowIdentity.Element](repeating: .init(title: "a", frame: frame, minimized: false, opaque: false), count: 2)
        func windows(_ n: UInt32) -> [WindowIdentity.Server] {
            (1...n).map { .init(id: $0, title: "a", frame: frame, onScreen: true) }
        }
        XCTAssertEqual(WindowIdentity.interchangeable([nil, nil], elements: elements, windows: windows(2)), [0: 0, 1: 1])
        XCTAssertEqual(WindowIdentity.interchangeable([nil, nil], elements: elements, windows: windows(3)), [:])
    }

    func testInterruptedTrialMovesNothing() {
        XCTAssertEqual(WindowIdentity.interruption(isCurrent: false, sinceInput: 9, elapsed: 0.1), .superseded)
        XCTAssertEqual(WindowIdentity.interruption(isCurrent: true, sinceInput: 0.01, elapsed: 0.1), .abortedByUser)
        XCTAssertNil(WindowIdentity.interruption(isCurrent: true, sinceInput: 2, elapsed: 0.1))
        for frontmost in [false, true] {
            XCTAssertEqual(WindowIdentity.afterTrial(.abortedByUser, appIsFrontmost: frontmost), .nothing)
            XCTAssertEqual(WindowIdentity.afterTrial(.superseded, appIsFrontmost: frontmost), .nothing)
            XCTAssertEqual(WindowIdentity.afterTrial(.raised, appIsFrontmost: frontmost), .focus)
        }
        XCTAssertEqual(WindowIdentity.afterTrial(.gaveUp, appIsFrontmost: false), .bringForward)
        XCTAssertEqual(WindowIdentity.afterTrial(.gaveUp, appIsFrontmost: true), .nothing)
    }

    func testUntitledWindowNoScanHasSeenIsUndecided() {
        let memory = HiddenWindowMemory(judgedLimit: 2)
        XCTAssertTrue(memory.isUndecided(id: 7, pid: 1, cgTitle: ""))
        XCTAssertFalse(memory.isUndecided(id: 7, pid: 1, cgTitle: "titled"))
        memory.judge(id: 7, pid: 1)
        XCTAssertFalse(memory.isUndecided(id: 7, pid: 1, cgTitle: ""))
        XCTAssertTrue(memory.isUndecided(id: 7, pid: 2, cgTitle: ""))   // id reused by another app
        memory.prune(keeping: [])
        XCTAssertTrue(memory.isUndecided(id: 7, pid: 1, cgTitle: ""))
        for id in [1, 2, 3] as [UInt32] { memory.judge(id: id, pid: 1) }
        XCTAssertTrue(memory.isUndecided(id: 1, pid: 1, cgTitle: ""))   // bounded
        memory.record(id: 9, pid: 1, hidden: true)
        XCTAssertFalse(memory.isUndecided(id: 9, pid: 1, cgTitle: ""))  // known helper: no wait
    }

    func testReleaseBeforeThePanelAppearedChoosesNothing() {
        var pending = PendingSwitch<Int>()
        XCTAssertTrue(pending.wait(highlighted: 2, cards: 3, searching: false, shown: false))
        XCTAssertFalse(pending.commits(highlighted: nil))
        XCTAssertFalse(WindowIdentity.keepsHighlight(cards: 3, touched: true, elapsed: nil))
    }

    // MARK: selection after the full list

    private func keys(_ ids: UInt32...) -> [Key] { ids.map { Key(pid: 1, id: $0) } }
    private func select(_ old: [Key], _ selected: Int, _ new: [Key], keep: Bool,
                        steps: Int = 0, backwards: Bool = false) -> Int {
        WindowIdentity.selection(old: old, selected: selected, new: new, keep: keep,
                                 steps: steps, backwards: backwards)
    }

    func testKeptHighlightFollowsTheWindowNotTheIndex() {
        // A minimized window (9) is inserted and the order changes during loading.
        XCTAssertEqual(select(keys(1, 2, 3), 2, keys(1, 9, 3, 2), keep: true, steps: 1), 2)
        XCTAssertEqual(select(keys(1, 2, 3), 1, keys(1, 9, 2, 3), keep: true), 2)
        // Shift wrapped to the last provisional card.
        XCTAssertEqual(select(keys(1, 2, 3), 2, keys(1, 2, 3, 9), keep: true, steps: -1, backwards: true), 2)
    }

    func testUnseenHighlightTakesTheFullDefaultWithWrapAround() {
        XCTAssertEqual(select(keys(1, 2), 1, keys(1, 9, 2), keep: false), 1)
        XCTAssertEqual(select(keys(1, 2), 1, keys(1, 9, 2), keep: false, backwards: true), 2)
        XCTAssertEqual(select([], 0, keys(1, 2, 3), keep: false, steps: -2, backwards: true), 0)
        XCTAssertEqual(select([], 0, keys(1, 2, 3), keep: false, steps: 5), 0)
        XCTAssertEqual(select([], 0, [], keep: false, steps: 1), 0)
    }

    func testClosedHighlightStaysInPlaceAndSamePIDMatters() {
        XCTAssertEqual(select(keys(1, 2, 3), 2, keys(1, 2), keep: true), 1)
        XCTAssertEqual(select(keys(1, 2), 1, [Key(pid: 2, id: 2), Key(pid: 1, id: 1), Key(pid: 1, id: 2)], keep: true), 2)
    }
}
