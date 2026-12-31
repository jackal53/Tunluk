import CoreGraphics
import Foundation

/// Rules that tie switcher cards to real windows. Geometry never decides between two
/// candidates: a refused match is better than a wrong one.
public enum WindowIdentity {
    /// Window-server side of a window. `title` is empty without Screen Recording.
    public struct Server {
        public let id: UInt32
        public let title: String
        public let frame: CGRect
        public let onScreen: Bool

        public init(id: UInt32, title: String, frame: CGRect, onScreen: Bool) {
            self.id = id; self.title = title; self.frame = frame; self.onScreen = onScreen
        }
    }

    /// Accessibility side of a window.
    public struct Element {
        public let title: String
        public let frame: CGRect
        public let minimized: Bool
        /// A window AX could not describe: it counts as a candidate but is never chosen.
        public let opaque: Bool

        public init(title: String, frame: CGRect, minimized: Bool, opaque: Bool = false) {
            self.title = title; self.frame = frame; self.minimized = minimized; self.opaque = opaque
        }
    }

    /// Identity of a card across two lists.
    public struct Key: Equatable {
        public let pid: Int32
        public let id: UInt32
        public let frame: CGRect

        public init(pid: Int32, id: UInt32, frame: CGRect = .zero) { self.pid = pid; self.id = id; self.frame = frame }

        public static func == (a: Key, b: Key) -> Bool { a.pid == b.pid && a.id == b.id }
    }

    private static let limit: CGFloat = 60

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }

    private static func conflicting(_ a: String, _ b: String) -> Bool {
        !a.isEmpty && !b.isEmpty && a != b
    }

    /// For each element of one app, the index of its server window, or nil. The result
    /// does not depend on the order of either list; ties stay unmatched.
    public static func match(elements: [Element], windows: [Server]) -> [Int?] {
        var result = [Int?](repeating: nil, count: elements.count)
        var taken = Set<Int>()

        func best(for element: Element) -> (index: Int, score: CGFloat)? {
            // A minimized window is never on screen.
            let allowed = windows.indices.filter { !(element.minimized && windows[$0].onScreen) }
            let titleExists = !element.title.isEmpty && allowed.contains { windows[$0].title == element.title }
            var scored = allowed.filter { !taken.contains($0) }.compactMap { i -> (index: Int, score: CGFloat)? in
                let mismatch = conflicting(element.title, windows[i].title)
                if mismatch && titleExists { return nil }
                let score = distance(element.frame, windows[i].frame) + (mismatch ? 50 : 0)
                return score < limit ? (i, score) : nil
            }
            if titleExists, scored.contains(where: { windows[$0.index].title == element.title }) {
                scored.removeAll { windows[$0.index].title != element.title }
            }
            if !element.minimized, scored.contains(where: { windows[$0.index].onScreen }) {
                scored.removeAll { !windows[$0.index].onScreen }
            }
            guard let top = scored.min(by: { $0.score < $1.score }),
                  scored.filter({ $0.score - top.score < 1 }).count == 1 else { return nil }
            return top
        }

        while true {
            var claims: [Int: [(element: Int, score: CGFloat)]] = [:]
            for e in elements.indices where result[e] == nil {
                if let b = best(for: elements[e]) { claims[b.index, default: []].append((e, b.score)) }
            }
            var progress = false
            for (window, claimants) in claims {
                guard let top = claimants.min(by: { $0.score < $1.score }),
                      claimants.filter({ $0.score - top.score < 1 }).count == 1 else { continue }
                result[top.element] = window
                taken.insert(window)
                progress = true
            }
            if !progress { return result }
        }
    }

    /// An element left unmatched still is one of these windows. Each takes one (front-most
    /// first) so it does not get a second card. Only for ordering, never for identity.
    public static func absorb(elements: [Element], windows: [Server]) -> [Int?] {
        var taken = Set<Int>()
        return elements.map { element in
            let found = windows.indices.first { i in
                let window = windows[i]
                return !taken.contains(i) && !(element.minimized && window.onScreen)
                    && distance(element.frame, window.frame) < limit
                    && !conflicting(element.title, window.title)
                    && (window.onScreen || (!window.title.isEmpty && window.title == element.title))
            }
            if let found { taken.insert(found) }
            return found
        }
    }

    /// Which element is the on-screen window `target`? `others` are the app's on-screen
    /// windows, front to back. `front` is the app's own hit test at the target's centre; it
    /// speaks only for the front-most of look-alikes. `ghosts` are known empty helpers.
    /// nil unless one answer is proven.
    public static func resolve(target: Server, others: [Server], elements: [Element],
                               ghosts: Set<UInt32> = [], front: () -> Int? = { nil }) -> Int? {
        proven(target: target, others: others, elements: elements, ghosts: ghosts, front: front)
            .flatMap { elements[$0].opaque ? nil : $0 }
    }

    private static func proven(target: Server, others: [Server], elements: [Element],
                               ghosts: Set<UInt32>, front: () -> Int?) -> Int? {
        guard target.onScreen else { return nil } // AX lists the current Space only.
        let near = elements.indices.filter {
            !elements[$0].minimized && Geometry.isNear(elements[$0].frame, target.frame)
        }
        let group = others.filter { Geometry.isNear($0.frame, target.frame) }
        let twins = group.filter { $0.id != target.id }
        /// The element whose title is unique on both sides.
        func titled(_ window: Server) -> Int? {
            guard !window.title.isEmpty, group.filter({ $0.title == window.title }).count <= 1 else { return nil }
            let found = near.filter { elements[$0].title == window.title }
            return found.count == 1 ? found[0] : nil
        }
        if !twins.contains(where: { !target.title.isEmpty && $0.title == target.title }),
           let only = titled(target) { return only }
        if twins.isEmpty {
            let sameTitle = near.filter { !target.title.isEmpty && elements[$0].title == target.title }
            return sameTitle.isEmpty && near.count == 1 ? near[0] : nil
        }
        guard let top = group.first, group.contains(where: { $0.id == target.id }) else { return nil }
        let hit = front().flatMap { near.contains($0) && !conflicting(top.title, elements[$0].title) ? $0 : nil }
        if top.id == target.id { return hit }
        // Elimination: as many elements as windows and all but the target proven.
        guard near.count == group.count, !group.contains(where: { ghosts.contains($0.id) }) else { return nil }
        var free = Set(near)
        for window in group where window.id != target.id {
            var proof = titled(window)
            if window.id == top.id, let hit {
                if let proof, proof != hit { return nil }
                proof = hit
            }
            guard let proof, free.remove(proof) != nil else { return nil }
        }
        guard let last = free.first, // exactly one, by the count check
              !conflicting(target.title, elements[last].title) else { return nil }
        return last
    }

    /// What choosing a card without an AX element does.
    public enum Activation: Equatable {
        case raise(Int)   // this element
        case appLevel     // activate and reopen the app: no sibling can be raised wrongly
        case front        // bring the app forward as it is, without picking a window
        case nothing
    }

    /// `onScreenWindows` counts the app's real windows on screen (no known ghosts).
    public static func activation(onScreen: Bool, resolved: Int?, listReadable: Bool,
                                  onScreenWindows: Int, appIsFrontmost: Bool) -> Activation {
        guard onScreen else { return .appLevel }   // another Space
        if let resolved { return .raise(resolved) }
        if !listReadable || onScreenWindows <= 1 { return .appLevel }
        // Ambiguous: from another app, showing this one beats a dead key press.
        return appIsFrontmost ? .nothing : .front
    }

    /// The whole decision for a card without an element. `target` is nil when its window
    /// is not on screen; `others` are the app's on-screen windows, front to back.
    public static func decide(target: Server?, others: [Server], elements: [Element], ghosts: Set<UInt32>,
                              appIsFrontmost: Bool, front: () -> Int?, expired: () -> Bool = { false }) -> Activation {
        let resolved = target.flatMap {
            resolve(target: $0, others: others, elements: elements, ghosts: ghosts, front: front)
        }
        return activation(onScreen: target != nil, resolved: expired() ? nil : resolved,
                          listReadable: elements.contains { !$0.opaque },
                          onScreenWindows: others.filter { !ghosts.contains($0.id) }.count,
                          appIsFrontmost: appIsFrontmost)
    }

    /// Gives look-alikes that `match` left open their window where the same proof as
    /// activation holds. `front` (an AX hit test) is only asked for such a group.
    public static func completing(_ matches: [Int?], elements: [Element], windows: [Server],
                                  ghosts: Set<UInt32>, front: (Server) -> Int?) -> [Int?] {
        var result = matches
        let onScreen = windows.filter { $0.onScreen }
        for i in windows.indices where windows[i].onScreen && !result.contains(i) {
            let target = windows[i]
            guard onScreen.filter({ Geometry.isNear($0.frame, target.frame) }).count > 1,
                  elements.indices.contains(where: {
                      result[$0] == nil && !elements[$0].minimized && Geometry.isNear(elements[$0].frame, target.frame)
                  }),
                  let e = resolve(target: target, others: onScreen, elements: elements, ghosts: ghosts,
                                  front: { front(target) }),
                  result[e] == nil else { continue }
            result[e] = i
        }
        return result
    }

    /// Look-alikes nothing tells apart: element index to window index, in equal numbers
    /// and with one title. Each window gets its own card (its thumbnail is right by
    /// construction); which element it is gets proven when it is raised.
    public static func interchangeable(_ matches: [Int?], elements: [Element], windows: [Server]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        for first in elements.indices where matches[first] == nil && result[first] == nil {
            let frame = elements[first].frame
            func open(_ i: Int) -> Bool {
                matches[i] == nil && !elements[i].minimized && !elements[i].opaque
                    && Geometry.isNear(elements[i].frame, frame)
            }
            let group = elements.indices.filter(open)
            let free = windows.indices.filter {
                windows[$0].onScreen && !matches.contains($0) && !result.values.contains($0)
                    && Geometry.isNear(windows[$0].frame, frame)
            }
            let title = elements[first].title
            guard group.contains(first), group.count > 1, group.count == free.count,
                  group.allSatisfy({ elements[$0].title == title }),
                  free.allSatisfy({ !conflicting(windows[$0].title, title) }) else { continue }
            for (element, window) in zip(group, free) { result[element] = window }
        }
        return result
    }

    /// Candidates to try for the `depth`-th window from the front, most likely first: AX
    /// usually lists front to back. `front` is the candidate the hit test named.
    public static func raiseOrder(count: Int, depth: Int, front: Int?, cap: Int = 6) -> [Int] {
        var order = Array(0..<count)
        // The hit names the front look-alike: never the answer behind it, always the answer at it.
        if let front, depth > 0 { order.removeAll { $0 == front } }
        if let likely = order.firstIndex(of: depth == 0 ? front ?? 0 : depth) {
            order.insert(order.remove(at: likely), at: 0)
        }
        return Array(order.prefix(cap))
    }

    /// How a trial raise ended.
    public enum RaiseOutcome: Equatable { case raised, ignored, gaveUp, abortedByUser, superseded }
    public enum AfterTrial: Equatable { case focus, bringForward, bringForwardAndRetry, nothing }

    /// A newer Cmd-Tab, or a key or click since the choice, ends the trial.
    public static func interruption(isCurrent: Bool, sinceInput: TimeInterval, elapsed: TimeInterval) -> RaiseOutcome? {
        if !isCurrent { return .superseded }
        return sinceInput < elapsed ? .abortedByUser : nil
    }

    /// After an interruption nothing moves: the user is already elsewhere.
    public static func afterTrial(_ outcome: RaiseOutcome, appIsFrontmost: Bool) -> AfterTrial {
        switch outcome {
        case .raised: return .focus
        case .ignored: return appIsFrontmost ? .nothing : .bringForwardAndRetry
        case .gaveUp: return appIsFrontmost ? .nothing : .bringForward
        case .abortedByUser, .superseded: return .nothing
        }
    }


    /// Both passes over the window-server list drop remembered empty helpers.
    public static func showsCard(id: UInt32, pid: Int32, title: String, memory: HiddenWindowMemory) -> Bool {
        !memory.hides(id: id, pid: pid, cgTitle: title)
    }

    /// The highlight stays on its window once the user acted on it or could have read it
    /// (the panel fades in over 0.15 s). A single card offered no choice.
    /// `elapsed` is nil while the panel has not been shown.
    public static func keepsHighlight(cards: Int, touched: Bool, elapsed: TimeInterval?) -> Bool {
        guard let elapsed else { return false }
        return cards > 1 && (touched || elapsed > 0.15)
    }

    /// Highlighted index after the full list replaced the provisional one. `keep`: the user
    /// acted on, or had time to read, the old highlight, so it stays on the same window.
    public static func selection(old: [Key], selected: Int, new: [Key], keep: Bool,
                                 steps: Int, backwards: Bool) -> Int {
        let count = new.count
        guard count > 0 else { return 0 }
        if keep, old.indices.contains(selected) {
            let card = old[selected]
            // Look-alikes without an id: stay on one of that app's, not on whatever has the index.
            return new.firstIndex(of: card)
                ?? new.indices.filter { new[$0].pid == card.pid && Geometry.isNear(new[$0].frame, card.frame) }
                    .min { abs($0 - selected) < abs($1 - selected) }
                ?? min(selected, count - 1)
        }
        let initial = WindowSwitchLogic.initialSelection(count: count, backwards: backwards) ?? 0
        return ((initial + steps) % count + count) % count
    }
}

/// A release that waits for the full list.
public struct PendingSwitch<Card> {
    public private(set) var isWaiting = false
    private var chosen: Card?

    public init() {}

    /// False if already waiting. With one provisional card there was nothing to choose.
    /// `shown`: a release before the panel appeared chose no card either.
    public mutating func wait(highlighted: Card?, cards: Int, searching: Bool, shown: Bool = true,
                              explicitChoice: Bool = false) -> Bool {
        guard !isWaiting else { return false }
        isWaiting = true
        // A click or accessibility action identifies a card even during fade-in.
        chosen = (explicitChoice || (shown && (searching || cards > 1))) ? highlighted : nil
        return true
    }

    public func isCancelKey(_ keyCode: Int) -> Bool { isWaiting && keyCode == 53 } // Esc

    public func commits(highlighted: Card?) -> Bool { chosen != nil || highlighted != nil }

    /// The chosen window by identity; if the full list lost it, the original card.
    public func card(full: [Card], highlighted: Card?, same: (Card, Card) -> Bool) -> Card? {
        chosen.map { kept in full.first { same($0, kept) } ?? kept } ?? highlighted
    }
}

/// Finds an AX element for one window-server id when nothing tells them apart: raise a
/// candidate, then look which window moved up. A window already in front needs none.
/// An app may ignore a raise while it is in the background, or carry it out late, so a
/// match after an unanswered raise only counts once the order has settled.
public struct VerifiedRaise {
    public enum Step: Equatable {
        case raise(Int)
        /// Wait and report whether anything else moves. If an earlier raise took until now to
        /// land, the last one needs as long: wait at least the time since the oldest unanswered raise.
        case confirm
        case done(Int)
        case giveUp
    }

    private let target: UInt32
    private let background: Bool
    private let original: UInt32?
    private var queue: [Int]
    private var last: Int?
    private var confirming = false
    private var unanswered: [Int] = []
    private var retried = false
    private var answered = false
    private var known: [UInt32: Int] = [:]   // window id to the candidate that shows it

    private var doubtful: Bool               // an earlier raise may still take effect

    /// `inFront`: the target already is the app's front window. `frontElement`: the candidate
    /// a hit test named for `front`. `background`: the app is not active, so a raise that
    /// must show and does not means that it ignores them. `doubtful`: earlier raises may land late.
    public init(target: UInt32, order: [Int], front: UInt32?, frontElement: Int?, inFront: Bool,
                background: Bool, doubtful: Bool = false) {
        self.target = target
        self.background = background
        self.doubtful = doubtful
        original = front
        queue = inFront ? [] : order
        if let front, let frontElement { known[front] = frontElement }
    }

    /// `moved`: the look-alike that came up since the last step, if any.
    public mutating func next(moved: UInt32?) -> Step {
        guard let raised = last else { return advance() }
        if confirming {
            confirming = false
            guard moved != nil else { return .done(raised) }
            // The match came from an earlier raise: try the unanswered ones again.
            queue = unanswered + queue.filter { !unanswered.contains($0) }
            unanswered = []
            doubtful = false
            return advance()
        }
        guard let moved else {
            unanswered.append(raised)
            doubtful = true
            return advance()
        }
        answered = true
        if moved == target {
            confirming = doubtful
            return doubtful ? .confirm : .done(raised)
        }
        if !doubtful { known[moved] = raised }
        return advance()
    }

    private mutating func advance() -> Step {
        if background, !answered, unanswered.count > (known.isEmpty ? 1 : 0) { return .giveUp }
        if queue.isEmpty, answered, !background, !retried {
            // Raising the window that was in front changes nothing the first time.
            retried = true
            queue = unanswered
            unanswered = []
        }
        guard !queue.isEmpty else { return .giveUp }
        last = queue.removeFirst()
        return .raise(last!)
    }

    /// Some raise had no effect. In the background that is worth a second try once active.
    public var ignored: Bool { !unanswered.isEmpty }

    /// After giving up: the candidate that puts the original front window back.
    public var restore: Int? { answered ? original.flatMap { known[$0] } : nil }

    /// Only the foremost peer can confirm a raise. It must also have overtaken a
    /// surviving window, which may be outside the group. A child can remain above it.
    public static func moved(before: [UInt32], after: [UInt32], group: Set<UInt32>) -> UInt32? {
        guard let place = after.firstIndex(where: group.contains),
              let old = before.firstIndex(of: after[place]),
              after[(place + 1)...].contains(where: { before[..<old].contains($0) }) else { return nil }
        return after[place]
    }
}
