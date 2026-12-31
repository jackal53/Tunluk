import Foundation

/// A macOS preference value Tunluk may have written.
public enum SettingValue: Equatable {
    case bool(Bool)
    case number(Double)
}

public enum SystemSettingID: String, CaseIterable {
    case tiledMargins, cornerRadius

    /// Interprets a stored preference. Outer nil = present with a type Tunluk can't preserve; inner nil = absent.
    public func parse(_ raw: Any?) -> SettingValue?? {
        guard let raw else { return .some(nil) }
        switch self {
        case .tiledMargins: return (raw as? Bool).map { .bool($0) }
        case .cornerRadius: return (raw as? NSNumber).map { .number($0.doubleValue) }
        }
    }

    /// Terminal command that sets the setting to `value` (nil = remove the key).
    public func manualCommand(for value: SettingValue?) -> String {
        let target: String
        switch self {
        case .tiledMargins: target = "com.apple.WindowManager EnableTiledWindowMargins"
        case .cornerRadius: target = "-g NSConvolutionOverride1"
        }
        switch value {
        case nil: return "defaults delete \(target)"
        case .bool(let b)?: return "defaults write \(target) -bool \(b ? "true" : "false")"
        case .number(let n)?: return "defaults write \(target) -float \(n)"
        }
    }
}

/// What Tunluk remembers about one setting it changed. A record exists from Tunluk's first write on.
/// Older versions (0.7.x) kept only a "wrote" flag, plus the original margins value; those have unknown fields.
public struct SettingRecord: Equatable {
    /// Value before Tunluk's first write; nil means the key was absent. Meaningful only if `originalKnown`.
    public var original: SettingValue?
    public var originalKnown: Bool
    /// Last value Tunluk intended to write; nil means "key removed". Meaningful only if `writtenKnown`.
    public var written: SettingValue?
    public var writtenKnown: Bool
    /// Only a successful, verified write can authorize automatic recovery.
    public var verified = true
    /// Historical guesses from 0.7.x are retained for compatibility, never as proof of ownership.
    public var acceptedWritten: [SettingValue?]
    public static let maxAccepted = 4

    public init(original: SettingValue?, originalKnown: Bool = true,
                written: SettingValue?, writtenKnown: Bool = true,
                acceptedWritten: [SettingValue?] = []) {
        self.original = original; self.originalKnown = originalKnown
        self.written = written; self.writtenKnown = writtenKnown
        self.acceptedWritten = acceptedWritten
    }

    /// Record to keep after a write attempt (`attempted`, saved beforehand) threw. `current` is the key re-read.
    public static func afterFailedWrite(previous: SettingRecord?, attempted: SettingRecord,
                                        current: SettingValue?) -> SettingRecord {
        if let previous, previous.verified, previous.writtenKnown, current == previous.written {
            return previous
        }
        var pending = attempted
        pending.verified = false
        return pending
    }

    /// Begin a new chain when an external edit superseded our last write. An unverified (pending) write that
    /// is visibly in place keeps its original; an original that was never known stays unknown.
    public static func next(existing: SettingRecord?, before: SettingValue?, written: SettingValue?) -> SettingRecord {
        let fresh = SettingRecord(original: before, written: written)
        guard let existing else { return fresh }
        if existing.writtenKnown && existing.written != before { return fresh }
        // 0.7.x records without a written value, or with guessed ones, are no proof the key is still ours.
        if existing.originalKnown && (!existing.writtenKnown || !existing.acceptedWritten.isEmpty) { return fresh }
        return SettingRecord(original: existing.original, originalKnown: existing.originalKnown, written: written)
    }

    /// Call only after verifying the new value. Returning to a known original closes
    /// the recovery chain even if the previous release could not prove ownership.
    public func afterVerifiedWrite(_ id: SystemSettingID, previous: SettingRecord?, before: SettingValue?) -> SettingRecord? {
        if let previous, previous.originalKnown, !previous.writtenKnown || previous.written == before {
            let target = id == .tiledMargins && previous.original == nil ? .bool(true) : previous.original
            if written == target { return nil }
        }
        return self
    }

    // MARK: text encoding ("absent", "on", "off", "n:<number>"); nil text = unknown

    public static func encode(_ v: SettingValue?) -> String {
        switch v {
        case nil: return "absent"
        case .bool(let b)?: return b ? "on" : "off"
        case .number(let n)?: return "n:\(n)"
        }
    }

    /// Outer nil = missing or unreadable; inner nil = absent.
    public static func decode(_ text: String?) -> SettingValue?? {
        switch text {
        case "absent": return .some(nil)
        case "on": return .some(.bool(true))
        case "off": return .some(.bool(false))
        case let t? where t.hasPrefix("n:"): guard let n = Double(t.dropFirst(2)), n.isFinite else { return nil }; return .some(.number(n))
        default: return nil
        }
    }

    public init(originalText: String?, writtenText: String?, acceptedWrittenText: String? = nil, verified: Bool = false) {
        let o = SettingRecord.decode(originalText), w = SettingRecord.decode(writtenText)
        let acc = (acceptedWrittenText ?? "").split(separator: ",").compactMap { SettingRecord.decode(String($0)) }
        self.init(original: o ?? nil, originalKnown: o != nil, written: w ?? nil, writtenKnown: w != nil,
                  acceptedWritten: Array(acc.suffix(SettingRecord.maxAccepted)))
        self.verified = verified && acc.isEmpty
    }

    /// nil text = field unknown (key must not be stored).
    public var originalText: String? { originalKnown ? SettingRecord.encode(original) : nil }
    public var writtenText: String? { writtenKnown ? SettingRecord.encode(written) : nil }
    /// Comma-separated encodings; nil when empty (key must not be stored).
    public var acceptedWrittenText: String? {
        acceptedWritten.isEmpty ? nil : acceptedWritten.map { SettingRecord.encode($0) }.joined(separator: ",")
    }
}

public protocol SystemSettingStore {
    func read(_ id: SystemSettingID) -> SettingValue?
    /// Writes (nil deletes the key) and throws unless the write is verified.
    func write(_ id: SystemSettingID, _ value: SettingValue?) throws
    func record(_ id: SystemSettingID) -> SettingRecord?
    /// nil removes the record and every stale field.
    func setRecord(_ id: SystemSettingID, _ record: SettingRecord?)
}

public enum SettingRestoreOutcome: Equatable {
    case notTouchedByTunluk
    case restored
    /// Restored from a 0.7.x record that did not know what Tunluk wrote.
    case restoredLegacy
    case alreadyOriginal
    /// Current value differs from what Tunluk wrote: the user changed it, so it is left alone.
    case leftUserChanged
    /// Not enough recorded to restore safely; left alone.
    case leftUnverifiable
    case keptByRequest
    /// Write failed. The record is kept; `manualCommand` is the Terminal command that does the restore by hand.
    case failed(reason: String, manualCommand: String)

    public var isFailure: Bool { if case .failed = self { return true } else { return false } }
}

public enum SystemSettingRestore {
    public struct Review: Equatable {
        public let current: SettingValue?
        public let target: SettingValue?
        fileprivate let record: SettingRecord
    }

    private static func valid(_ value: SettingValue?, for id: SystemSettingID) -> Bool {
        switch (id, value) {
        case (_, nil), (.tiledMargins, .bool?): return true
        case (.cornerRadius, .number(let n)?): return n.isFinite
        default: return false
        }
    }

    /// An absent original margins key requires explicit true on the owner's Mac.
    private static func snapshot(_ id: SystemSettingID, store: SystemSettingStore) -> Review? {
        guard let record = store.record(id), record.originalKnown,
              valid(record.original, for: id), valid(record.written, for: id) else { return nil }
        let target = id == .tiledMargins && record.original == nil ? .bool(true) : record.original
        return Review(current: store.read(id), target: target, record: record)
    }

    public static func candidate(_ id: SystemSettingID, store: SystemSettingStore) -> Review? {
        guard let review = snapshot(id, store: store), review.current != review.target,
              !review.record.writtenKnown || review.current == review.record.written else { return nil }
        return review
    }

    public static func restore(_ id: SystemSettingID, store: SystemSettingStore,
                               confirm: (Review) -> Bool? = { _ in nil }) -> SettingRestoreOutcome {
        guard let review = snapshot(id, store: store) else {
            return store.record(id) == nil ? .notTouchedByTunluk : .leftUnverifiable
        }
        if review.current == review.target {
            store.setRecord(id, nil)
            return .alreadyOriginal
        }
        if review.record.writtenKnown && review.current != review.record.written {
            store.setRecord(id, nil)
            return .leftUserChanged
        }
        let needsConsent = !review.record.verified || !review.record.writtenKnown || !review.record.acceptedWritten.isEmpty
        if needsConsent {
            guard let decision = confirm(review) else { return .leftUnverifiable }
            if !decision { return .keptByRequest }
        }
        guard snapshot(id, store: store) == review else { return .leftUserChanged }
        do {
            try store.write(id, review.target)
        } catch {
            return .failed(reason: error.localizedDescription, manualCommand: id.manualCommand(for: review.target))
        }
        store.setRecord(id, nil)
        return needsConsent ? .restoredLegacy : .restored
    }

    /// The record (original + intended value) is saved BEFORE the write: a write can throw after it changed
    /// something, and nothing may go untracked.
    public static func write(_ id: SystemSettingID, _ written: SettingValue?, store: SystemSettingStore) throws {
        let previous = store.record(id)
        let before = store.read(id)
        guard before != written else { return }
        let attempted = SettingRecord.next(existing: previous, before: before, written: written)
        var pending = attempted
        pending.verified = false
        store.setRecord(id, pending)
        do {
            try store.write(id, written)
            store.setRecord(id, attempted.afterVerifiedWrite(id, previous: previous, before: before))
        } catch {
            // The key may or may not have changed: re-read it and keep the record that matches reality.
            let unchanged = previous.flatMap { $0.written == before ? $0 : nil }
            store.setRecord(id, SettingRecord.afterFailedWrite(previous: unchanged, attempted: attempted, current: store.read(id)))
            throw error
        }
    }

    public static func restoreAll(store: SystemSettingStore) -> [(id: SystemSettingID, outcome: SettingRestoreOutcome)] {
        SystemSettingID.allCases.map { ($0, restore($0, store: store)) }
    }
}
