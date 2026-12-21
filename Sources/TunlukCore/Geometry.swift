import Foundation
import CoreGraphics

/// One physical display. All rects use the *global top-left* coordinate space
/// shared by Quartz events, CGWindowList and the Accessibility API
/// (origin = top-left of the primary display, y grows downward).
public struct DisplayInfo: Equatable, Sendable {
    public let id: UInt32
    public let frame: CGRect
    public let visibleFrame: CGRect

    public init(id: UInt32, frame: CGRect, visibleFrame: CGRect) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

public enum Geometry {
    /// Converts between Cocoa (bottom-left origin) and Quartz/AX (top-left origin).
    /// The formula is its own inverse. `primaryHeight` is the height of the
    /// primary display (`NSScreen.screens[0]`).
    public static func flip(_ r: CGRect, primaryHeight h: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    public static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Display under the point. Max edges are exclusive so a shared boundary
    /// belongs to exactly one display; a point outside every display (cursor
    /// pinned at the far edge) resolves to the nearest one.
    public static func display(at p: CGPoint, in displays: [DisplayInfo]) -> DisplayInfo? {
        if let d = displays.first(where: {
            p.x >= $0.frame.minX && p.x < $0.frame.maxX && p.y >= $0.frame.minY && p.y < $0.frame.maxY
        }) { return d }
        return displays.min { distance(p, $0.frame) < distance(p, $1.frame) }
    }

    public static func sizeNear(_ a: CGSize, _ b: CGSize, tolerance t: CGFloat = 2) -> Bool {
        abs(a.width - b.width) <= t && abs(a.height - b.height) <= t
    }

    public static func isNear(_ a: CGRect, _ b: CGRect, tolerance t: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= t && abs(a.minY - b.minY) <= t && sizeNear(a.size, b.size, tolerance: t)
    }

    /// Keeps a window reachable: if less than `minVisible` points of it are on any
    /// display (monitor unplugged, resolution changed) it is moved, and shrunk if
    /// needed, into the nearest display's visible frame.
    public static func ensureVisible(_ rect: CGRect, displays: [DisplayInfo], minVisible: CGFloat = 60) -> CGRect {
        guard !displays.isEmpty else { return rect }
        for d in displays {
            let i = rect.intersection(d.visibleFrame)
            if !i.isNull, i.width >= min(minVisible, rect.width), i.height >= min(minVisible, rect.height) {
                return rect
            }
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let target = displays.min {
            distance(center, $0.visibleFrame) < distance(center, $1.visibleFrame)
        }!.visibleFrame
        var r = rect
        r.size.width = min(r.width, target.width)
        r.size.height = min(r.height, target.height)
        r.origin.x = min(max(r.minX, target.minX), target.maxX - r.width)
        r.origin.y = min(max(r.minY, target.minY), target.maxY - r.height)
        return r
    }
}
