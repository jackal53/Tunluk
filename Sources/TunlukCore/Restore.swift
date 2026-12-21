import Foundation
import CoreGraphics

public enum RestorePlacement {
    /// Frame for a snapped window that the user starts dragging: original size,
    /// with the cursor at the same *relative* horizontal position of the title
    /// bar and the same vertical grab offset, so the window
    /// does not jump away from the pointer.
    /// With `visible`, the result is clamped into that frame (x and y).
    public static func frame(current: CGRect, restoreSize: CGSize, cursor: CGPoint,
                             visible: CGRect? = nil) -> CGRect {
        let ratio: CGFloat = current.width > 0
            ? min(max((cursor.x - current.minX) / current.width, 0), 1)
            : 0.5
        var x = cursor.x - ratio * restoreSize.width
        let grabY = min(max(cursor.y - current.minY, 0), max(restoreSize.height - 1, 0))
        var y = cursor.y - grabY
        if let v = visible {
            x = min(max(x, v.minX), max(v.minX, v.maxX - restoreSize.width))
            y = min(max(y, v.minY), max(v.minY, v.maxY - restoreSize.height))
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: restoreSize.width, height: restoreSize.height)
    }
}

public struct SnapRecord: Equatable, Sendable, Codable {
    /// Geometry before the *first* snap; survives chains of snaps.
    public let originalFrame: CGRect
    public let snappedFrame: CGRect
    public let zone: SnapZone
    public let displayID: UInt32
    /// Owner process of the window when recorded (nil for records saved by older versions).
    public let ownerPID: Int32?

    public init(originalFrame: CGRect, snappedFrame: CGRect, zone: SnapZone, displayID: UInt32,
                ownerPID: Int32? = nil) {
        self.ownerPID = ownerPID
        self.originalFrame = originalFrame
        self.snappedFrame = snappedFrame
        self.zone = zone
        self.displayID = displayID
    }
}

public enum SnapHeuristics {
    /// True if `frame` matches the visible frame, any predefined zone or any
    /// Düzen paneli cell (for any of the given gaps) within `tolerance` points.
    /// Used to recognise windows snapped/maximised by something other than
    /// this run of Tunluk.
    public static func looksSnapped(_ frame: CGRect, visible: CGRect, gaps: [CGFloat],
                                    tolerance: CGFloat = 4) -> Bool {
        if Geometry.isNear(frame, visible, tolerance: tolerance) { return true }
        for gap in gaps {
            for zone in SnapZone.allCases
            where Geometry.isNear(frame, LayoutEngine.frame(for: zone, in: visible, gap: gap), tolerance: tolerance) {
                return true
            }
            for layout in SnapBar.layouts {
                for unit in layout
                where Geometry.isNear(frame, LayoutEngine.frame(unit: unit, in: visible, gap: gap), tolerance: tolerance) {
                    return true
                }
            }
        }
        return false
    }

    /// "Normal" size for a window that looks snapped but has no record:
    /// 55 % x 70 % of the visible frame (min 640 x 480), never larger than the
    /// current size. Returns nil when the window is already that small.
    public static func normalSize(current: CGSize, visible: CGRect) -> CGSize? {
        let tw = max(visible.width * 0.55, 640)
        let th = max(visible.height * 0.70, 480)
        let size = CGSize(width: min(tw, current.width).rounded(), height: min(th, current.height).rounded())
        return Geometry.sizeNear(size, current, tolerance: 1) ? nil : size
    }
}

/// Bounded memory of snapped windows, keyed by CGWindowID.
public struct RestoreStore: Sendable {
    private var records: [UInt32: SnapRecord] = [:]
    private var order: [UInt32] = []
    public let capacity: Int

    public init(capacity: Int = 256) { self.capacity = capacity }

    public var count: Int { records.count }

    public struct Entry: Equatable, Sendable, Codable {
        public let windowID: UInt32
        public let record: SnapRecord
        public init(windowID: UInt32, record: SnapRecord) { self.windowID = windowID; self.record = record }
    }

    /// Records oldest first (LRU order), suitable for persistence.
    public func export() -> [Entry] {
        order.compactMap { id in records[id].map { Entry(windowID: id, record: $0) } }
    }

    /// Replaces the contents with `entries` (oldest first); capacity is enforced.
    public mutating func load(_ entries: [Entry]) {
        records.removeAll()
        order.removeAll()
        for e in entries { recordSnap(windowID: e.windowID, e.record) }
    }

    public func record(for id: UInt32) -> SnapRecord? { records[id] }

    public mutating func recordSnap(windowID id: UInt32, _ record: SnapRecord) {
        records[id] = record
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > capacity {
            records.removeValue(forKey: order.removeFirst())
        }
    }

    /// Removes the record and returns it only if the window still has the size
    /// we gave it. A different size means the user resized it manually, so the
    /// stale original must not be applied.
    public mutating func takeIfStillSnapped(windowID id: UInt32, currentFrame: CGRect,
                                            tolerance: CGFloat = 3, ownerPID: Int32? = nil) -> SnapRecord? {
        guard let r = records.removeValue(forKey: id) else { return nil }
        order.removeAll { $0 == id }
        if let a = r.ownerPID, let b = ownerPID, a != b { return nil }   // recycled window id
        return Geometry.sizeNear(r.snappedFrame.size, currentFrame.size, tolerance: tolerance) ? r : nil
    }

    /// Keeps a record valid after the window was resized together with its neighbour.
    /// Returns true when a record actually changed.
    @discardableResult
    public mutating func updateSnappedFrame(windowID id: UInt32, to frame: CGRect) -> Bool {
        guard let r = records[id], r.snappedFrame != frame else { return false }
        records[id] = SnapRecord(originalFrame: r.originalFrame, snappedFrame: frame, zone: r.zone,
                                 displayID: r.displayID, ownerPID: r.ownerPID)
        return true
    }

    public mutating func forget(windowID id: UInt32) {
        records.removeValue(forKey: id)
        order.removeAll { $0 == id }
    }

    /// Drops records for windows that no longer exist.
    public mutating func retainOnly(_ live: Set<UInt32>) {
        for id in order where !live.contains(id) { records.removeValue(forKey: id) }
        order.removeAll { !live.contains($0) }
    }
}

/// Persisted form of the restore records. Window ids restart at boot, so the
/// records are only valid for the boot they were saved in.
public struct RestoreSnapshot: Codable, Equatable, Sendable {
    public var bootTime: Int64?
    public var entries: [RestoreStore.Entry]

    public init(bootTime: Int64?, entries: [RestoreStore.Entry]) {
        self.bootTime = bootTime
        self.entries = entries
    }

    /// Entries to restore for the running boot; a missing or different boot time drops everything.
    public func validEntries(currentBootTime: Int64?) -> [RestoreStore.Entry] {
        guard let saved = bootTime, let now = currentBootTime, saved == now else { return [] }
        return entries
    }
}
