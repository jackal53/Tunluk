import Foundation

/// Identifiers and ordering rules for the window switcher. No AppKit dependency.
public enum WindowSwitchLogic {
    /// Reserve Control–Option for VoiceOver, including chords with additional modifiers.
    public static func isVoiceOverChord(control: Bool, option: Bool) -> Bool {
        control && option
    }

    private static let searchLocale = Locale(identifier: "tr_TR")

    private static func normalized(_ text: String) -> String {
        text.lowercased(with: searchLocale)
            .folding(options: .diacriticInsensitive, locale: searchLocale)
    }

    private static func matches(title: String, appName: String, normalizedQuery: String) -> Bool {
        normalized(title).contains(normalizedQuery) || normalized(appName).contains(normalizedQuery)
    }

    public static func matches(title: String, appName: String, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return needle.isEmpty || matches(title: title, appName: appName, normalizedQuery: normalized(needle))
    }

    public static func filteredIndices(_ entries: [(String, String)], query: String) -> [Int] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return Array(entries.indices) }
        let search = normalized(needle)
        return entries.indices.filter {
            matches(title: entries[$0].0, appName: entries[$0].1, normalizedQuery: search)
        }
    }

    public static func clampedSelection(_ selected: Int, count: Int) -> Int? {
        count > 0 ? min(max(selected, 0), count - 1) : nil
    }
    public struct Entry: Equatable {
        public let id: UInt32
        public let visible: Bool
        public let zOrder: Int?

        public init(id: UInt32, visible: Bool, zOrder: Int?) {
            self.id = id; self.visible = visible; self.zOrder = zOrder
        }
    }

    /// The front visible window stays first; recent focus orders the rest.
    public static func ordered(_ entries: [Entry], mru: [UInt32]) -> [UInt32] {
        // Duplicate ids in the MRU list must not trap; the most recent (first) rank wins.
        let ranks = Dictionary(mru.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let front = entries.filter { $0.visible && $0.zOrder != nil }
            .min { $0.zOrder! < $1.zOrder! }?.id
        return entries.enumerated().sorted { a, b in
            if a.element.id == b.element.id { return a.offset < b.offset }   // strict ordering for duplicates
            if a.element.id == front { return true }
            if b.element.id == front { return false }
            let ar = ranks[a.element.id], br = ranks[b.element.id]
            if let ar, let br { return ar < br }
            if ar != nil { return true }
            if br != nil { return false }
            if a.element.visible != b.element.visible { return a.element.visible }
            if let az = a.element.zOrder, let bz = b.element.zOrder, az != bz { return az < bz }
            return a.offset < b.offset
        }.map(\.element.id)
    }

    public static func step(_ current: Int, count: Int, backwards: Bool = false) -> Int? {
        guard count > 0 else { return nil }
        return ((current + (backwards ? -1 : 1)) % count + count) % count
    }

    /// The first invocation selects the previous window, including a quick tap.
    public static func initialSelection(count: Int, backwards: Bool = false) -> Int? {
        count > 1 ? (backwards ? count - 1 : 1) : (count == 1 ? 0 : nil)
    }

    /// CG-only windows (no AX match) that are not on screen are shown as "other Space"
    /// only when they look like real windows; menu-bar shadows and helpers are dropped.
    public static func isOtherSpaceCandidate(layer: Int, isOnScreen: Bool, title: String,
                                             width: Double, height: Double, alpha: Double,
                                             appHidden: Bool) -> Bool {
        layer == 0 && !isOnScreen && !title.isEmpty && width >= 200 && height >= 100
            && alpha > 0 && !appHidden
    }

    /// Identity used to drop duplicate windows (same pid, title and frame).
    public static func dedupeKey(pid: Int32, title: String, x: Double, y: Double,
                                 width: Double, height: Double) -> String {
        "\(pid)|\(title)|\(Int(x.rounded()))|\(Int(y.rounded()))|\(Int(width.rounded()))|\(Int(height.rounded()))"
    }
}

extension WindowSwitchLogic {
    // The restore request can succeed before the Dock animation completes.
    public static func awaitRestore(current: () -> Bool, minimized: () -> Bool?,
                                    now: () -> TimeInterval, pause: () -> Void) -> Bool {
        let deadline = now() + 1.2
        while current() && now() < deadline {
            if minimized() == false { return current() && now() < deadline }
            guard current(), now() < deadline else { return false }
            pause()
        }
        return false
    }
}
