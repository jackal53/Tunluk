import Foundation
import CoreGraphics

/// What a linked neighbour's record should say after an attempted resize.
public enum LinkWrite {
    /// Only the parts that were really written are remembered, so a failed write is tried again.
    public static func updated(last: CGRect, target: CGRect, positioned: Bool, sized: Bool) -> CGRect {
        var result = last
        if positioned { result.origin = target.origin }
        if sized { result.size = target.size }
        return result
    }
}

/// What the 60 ms deferred restore at drop time should do.
public enum DeferredRestore {
    public enum Action: Equatable { case apply, putRecordBack, nothing }

    /// If the window was grabbed again in the meantime, the restore is skipped and the original size goes
    /// back on record (unless a newer record already exists), so the next restore still has it.
    public static func action(leftButtonDown: Bool, hasPendingRecord: Bool, recordAlreadyStored: Bool) -> Action {
        guard leftButtonDown else { return .apply }
        return hasPendingRecord && !recordAlreadyStored ? .putRecordBack : .nothing
    }
}
