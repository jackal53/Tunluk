import Foundation
import CoreGraphics

/// Layout bar: a small panel at the top centre of the screen that
/// appears while dragging; dropping a window on one of its cells applies that
/// cell of the layout. Pure geometry here, drawing in the app target.
public enum SnapBar {
    /// Layouts as unit rects (top-left origin), shown left to right.
    public static let layouts: [[CGRect]] = [
        [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 1)],
        [CGRect(x: 0, y: 0, width: 0.65, height: 1), CGRect(x: 0.65, y: 0, width: 0.35, height: 1)],
        [CGRect(x: 0, y: 0, width: 0.35, height: 1), CGRect(x: 0.35, y: 0, width: 0.65, height: 1)],
        [CGRect(x: 0, y: 0, width: 1.0 / 3, height: 1), CGRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1),
         CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1)],
        [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
         CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)],
        [CGRect(x: 0, y: 0, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
         CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)],
        // Full screen (fills the visible area; not macOS's separate full-screen Space)
        [CGRect(x: 0, y: 0, width: 1, height: 1)]
    ]

    public static let tileSize = CGSize(width: 76, height: 48)
    public static let padding: CGFloat = 10
    public static let spacing: CGFloat = 10
    public static let cellInset: CGFloat = 1.5

    public static var size: CGSize {
        let n = CGFloat(layouts.count)
        return CGSize(width: padding * 2 + n * tileSize.width + (n - 1) * spacing,
                      height: padding * 2 + tileSize.height)
    }

    /// Bar position: top centre of the visible frame (just below the menu bar),
    /// so the top-edge "maximize" strip above it still works.
    /// On narrow screens the bar is clamped to the visible width (tiles scale down, see `tileFrame`).
    public static func frame(on visible: CGRect) -> CGRect {
        let w = max(min(size.width, visible.width), 1)
        let x = min(max((visible.midX - w / 2).rounded(), visible.minX), visible.maxX - w)
        return CGRect(x: x, y: visible.minY + 8, width: w, height: size.height)
    }

    public static func tileFrame(_ i: Int, in bar: CGRect) -> CGRect {
        let s = min(bar.width / size.width, 1)   // horizontal scale for clamped bars
        return CGRect(x: bar.minX + (padding + CGFloat(i) * (tileSize.width + spacing)) * s, y: bar.minY + padding,
                      width: tileSize.width * s, height: tileSize.height)
    }

    public static func cellFrame(layout i: Int, cell j: Int, in bar: CGRect) -> CGRect {
        let t = tileFrame(i, in: bar)
        let u = layouts[i][j]
        return CGRect(x: t.minX + u.minX * t.width, y: t.minY + u.minY * t.height,
                      width: u.width * t.width, height: u.height * t.height).insetBy(dx: cellInset, dy: cellInset)
    }

    public static func hit(_ p: CGPoint, bar: CGRect) -> (layout: Int, cell: Int)? {
        for i in layouts.indices {
            for j in layouts[i].indices
            where cellFrame(layout: i, cell: j, in: bar).insetBy(dx: -cellInset, dy: -cellInset).contains(p) {
                return (layout: i, cell: j)
            }
        }
        return nil
    }

    /// Where the cursor must be for the bar to show. Larger once it is shown
    /// (hysteresis) so it doesn't flicker while the user aims at a cell.
    public static func activationRect(bar: CGRect, shown: Bool) -> CGRect {
        let extra: CGFloat = shown ? 70 : 20
        let below: CGFloat = shown ? 60 : 12
        let top = bar.minY - 300   // up to and beyond the top screen edge
        return CGRect(x: bar.minX - extra, y: top, width: bar.width + 2 * extra, height: bar.maxY + below - top)
    }
}

extension SnapZone {
    /// The predefined zone whose anchoring best matches an arbitrary unit rect
    /// (used to keep too-large windows attached to the right side).
    public static func anchorZone(forUnit u: CGRect) -> SnapZone {
        let l = u.minX < 0.01, r = u.maxX > 0.99, t = u.minY < 0.01, b = u.maxY > 0.99
        switch (l, r, t, b) {
        case (true, true, true, true): return .maximize
        case (true, true, true, false): return .topHalf
        case (true, true, false, true): return .bottomHalf
        case (true, false, true, true): return .leftHalf
        case (false, true, true, true): return .rightHalf
        case (true, false, true, false): return .topLeft
        case (true, false, false, true): return .bottomLeft
        case (false, true, true, false): return .topRight
        case (false, true, false, true): return .bottomRight
        default: return .centerThird
        }
    }
}

/// Cells follow the palette's reading order, including asymmetric layouts.
public enum PlacementAssistLayout {
    public static func remaining(in cells: [CGRect], filled: CGRect) -> [CGRect] {
        guard cells.contains(filled) else { return [] }
        return cells.filter { $0 != filled }
    }

    public static func remaining(after zone: SnapZone) -> [CGRect] {
        let cells: [SnapZone]
        switch zone {
        case .leftHalf, .rightHalf: cells = [.leftHalf, .rightHalf]
        case .topHalf, .bottomHalf: cells = [.topHalf, .bottomHalf]
        case .leftThird, .centerThird, .rightThird: cells = [.leftThird, .centerThird, .rightThird]
        case .leftTwoThirds: cells = [.leftTwoThirds, .rightThird]
        case .rightTwoThirds: cells = [.leftThird, .rightTwoThirds]
        case .topLeft, .topRight, .bottomLeft, .bottomRight: cells = [.topLeft, .topRight, .bottomLeft, .bottomRight]
        case .maximize, .center: return []
        }
        return remaining(in: cells.map(\.unitRect), filled: zone.unitRect)
    }
}
