import Foundation

/// A macOS preference value Tunluk may have written.
public enum SettingValue: Equatable {
    case bool(Bool)
    case number(Double)
}

public enum SystemSettingID: String, CaseIterable {
    case tiledMargins, cornerRadius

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
    /// Values Tunluk may also have left in the key (nil = removed key), besides `written`: filled only when a
    /// write failed with the key in an unknown state, so earlier Tunluk values stay recognisable at restore time
    /// (A, failed B, failed C with the key still at A). Bounded, deduped, emptied by any verified write.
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
        if let previous {
            if previous.writtenKnown, current == previous.written { return previous }   // write had no effect
            if current == attempted.written { return attempted }                          // write took effect (verified)
            if !previous.writtenKnown { return previous }                                 // legacy: stays permissive
            var both = attempted                                                           // unknown state: accept all of ours
            var set: [SettingValue?] = []
            for v in previous.acceptedWritten + [previous.written] where v != attempted.written && !set.contains(where: { $0 == v }) {
                set.append(v)
            }
            both.acceptedWritten = Array(set.suffix(maxAccepted))
            return both
        }
        return attempted
    }

    /// Record to store BEFORE a write of `written` (nil = remove key). `before` is the value just read.
    /// The original is captured once and kept across later writes, including nil writes.
    public static func next(existing: SettingRecord?, before: SettingValue?, written: SettingValue?) -> SettingRecord {
        guard let existing else { return SettingRecord(original: before, written: written) }
        return SettingRecord(original: existing.original, originalKnown: existing.originalKnown,
                             written: written, writtenKnown: true)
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
        case let t? where t.hasPrefix("n:"): return Double(t.dropFirst(2)).map { .some(.number($0)) }
        default: return nil
        }
    }

    public init(originalText: String?, writtenText: String?, acceptedWrittenText: String? = nil) {
        let o = SettingRecord.decode(originalText), w = SettingRecord.decode(writtenText)
        let acc = (acceptedWrittenText ?? "").split(separator: ",").compactMap { SettingRecord.decode(String($0)) }
        self.init(original: o ?? nil, originalKnown: o != nil, written: w ?? nil, writtenKnown: w != nil,
                  acceptedWritten: Array(acc.suffix(SettingRecord.maxAccepted)))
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
    /// Write failed. The record is kept; `manualCommand` is the Terminal command that does the restore by hand.
    case failed(reason: String, manualCommand: String)

    public var isFailure: Bool { if case .failed = self { return true } else { return false } }
}

public enum SystemSettingRestore {
    /// Reverts only settings whose current value is still the one Tunluk wrote.
    public static func restore(_ id: SystemSettingID, store: SystemSettingStore) -> SettingRestoreOutcome {
        guard let record = store.record(id) else { return .notTouchedByTunluk }
        // Radius records from 0.7.x did not store the original; the old behaviour was to delete the key.
        let original: SettingValue?
        if record.originalKnown { original = record.original }
        else if id == .cornerRadius { original = nil }
        else { store.setRecord(id, nil); return .leftUnverifiable }

        // Target of the restore. Observed on a real Mac (owner-verified, not re-run by us): deleting
        // EnableTiledWindowMargins does NOT bring the margins back, an explicit `true` does. So for margins an
        // absent original means "write true". Radius keeps absent = delete the key.
        let target: SettingValue? = (id == .tiledMargins && original == nil) ? .bool(true) : original

        let current = store.read(id)
        if current == target {
            // Nothing to write, whoever set it (Tunluk or the user): it is already the target.
            store.setRecord(id, nil)
            return .alreadyOriginal
        }
        // A missing margins key behaves like margins off (deleting it does not bring them back), so when the
        // target is an explicit `true`, an absent key is restored too, whoever removed it.
        let absentMargins = id == .tiledMargins && target == .bool(true) && current == nil
        let isOurs = current == record.written || record.acceptedWritten.contains { $0 == current } || absentMargins
        if record.writtenKnown, !isOurs {
            store.setRecord(id, nil)
            return .leftUserChanged
        }
        do {
            try store.write(id, target)
        } catch {
            return .failed(reason: error.localizedDescription, manualCommand: id.manualCommand(for: target))
        }
        store.setRecord(id, nil)
        return record.writtenKnown ? .restored : .restoredLegacy
    }

    public static func restoreAll(store: SystemSettingStore) -> [(id: SystemSettingID, outcome: SettingRestoreOutcome)] {
        SystemSettingID.allCases.map { ($0, restore($0, store: store)) }
    }
}
