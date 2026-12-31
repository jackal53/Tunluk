import Foundation

/// Decides which windows are empty helper surfaces that must not become switcher cards.
public enum WindowCardFilter {
    /// Preserve MRU order and omit possible helpers until the full scan resolves them.
    public static func confirmed<Card>(_ cards: [Card], undecided: KeyPath<Card, Bool>) -> [Card] {
        cards.filter { !$0[keyPath: undecided] }
    }

    /// During the fade a missing card may be the real MRU target. Wait for it
    /// unless the user explicitly searched, navigated, or saw a choice.
    public static func canChoosePartial(partial: Bool, searching: Bool, cards: Int,
                                        touched: Bool, elapsed: TimeInterval?) -> Bool {
        !partial || searching || WindowIdentity.keepsHighlight(cards: cards, touched: touched, elapsed: elapsed)
    }

    public enum Child: Equatable {
        case titleBarButton
        case staticText(String?) // nil: value could not be read
        case other
    }

    /// A nil fact means "could not be read"; any doubt keeps the window.
    /// `children` is last and lazy, so extra AX calls happen only for real candidates.
    public static func isEmptyShell(subrole: String, title: String?, cgTitle: String, minimized: Bool?,
                                    modal: () -> Bool?, main: () -> Bool?, focused: () -> Bool?,
                                    children: () -> [Child]?) -> Bool {
        guard subrole == "AXDialog", title == "", cgTitle.isEmpty, minimized == false,
              modal() == false, main() == false, focused() == false,
              let content = children() else { return false }
        // Nothing but window chrome: a genuine dialog has a label, a control or a picture.
        return content.allSatisfy { $0 == .titleBarButton || $0 == .staticText("") }
    }

    /// An app whose only window looks empty keeps its card.
    public static func hides(emptyShell: Bool, appHasStandardWindow: Bool) -> Bool {
        emptyShell && appHasStandardWindow
    }
}

/// Window IDs the last full scan hid, for the passes that have no Accessibility data.
public final class HiddenWindowMemory: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var entries: [(id: UInt32, pid: Int32)] = []
    /// Windows a full scan has seen, so the fast list may draw them.
    private var judged: [(id: UInt32, pid: Int32)] = []
    private let judgedLimit: Int

    public init(limit: Int = 64, judgedLimit: Int = 512) {
        self.limit = limit
        self.judgedLimit = judgedLimit
    }

    public func judge(id: UInt32, pid: Int32) {
        lock.lock()
        defer { lock.unlock() }
        judged.removeAll { $0.id == id }
        judged.append((id, pid))
        if judged.count > judgedLimit { judged.removeFirst(judged.count - judgedLimit) }
    }

    /// Untitled and never seen by a full scan: it may be an empty helper.
    public func isUndecided(id: UInt32, pid: Int32, cgTitle: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cgTitle.isEmpty && !judged.contains { $0.id == id && $0.pid == pid }
            && !entries.contains { $0.id == id && $0.pid == pid }
    }

    public func record(id: UInt32, pid: Int32, hidden: Bool) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.id == id }
        guard hidden else { return }
        entries.append((id, pid))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    public func prune(keeping live: Set<UInt32>) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { !live.contains($0.id) }
        judged.removeAll { !live.contains($0.id) }
    }

    /// A window that has gained a title is real again, even before the next full scan.
    public func hides(id: UInt32, pid: Int32, cgTitle: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cgTitle.isEmpty && entries.contains { $0.id == id && $0.pid == pid }
    }
}
