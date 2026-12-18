import Foundation
import CoreGraphics

public enum SnapZone: String, CaseIterable, Codable, Sendable {
    case maximize
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds
    case center

    /// Zone as a fraction of the visible frame (top-left origin).
    public var unitRect: CGRect {
        let t: CGFloat = 1.0 / 3.0
        switch self {
        case .maximize:       return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .leftHalf:       return CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf:      return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .topHalf:        return CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .bottomHalf:     return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .topLeft:        return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRight:       return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft:     return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight:    return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .leftThird:      return CGRect(x: 0, y: 0, width: t, height: 1)
        case .centerThird:    return CGRect(x: t, y: 0, width: t, height: 1)
        case .rightThird:     return CGRect(x: 2 * t, y: 0, width: t, height: 1)
        case .leftTwoThirds:  return CGRect(x: 0, y: 0, width: 2 * t, height: 1)
        case .rightTwoThirds: return CGRect(x: t, y: 0, width: 2 * t, height: 1)
        case .center:         return CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.8)
        }
    }

    public var isCorner: Bool {
        switch self {
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return true
        default: return false
        }
    }

    public enum Anchor: Sendable { case leading, center, trailing }

    /// Which side of the target a too-large window should stay attached to.
    public var horizontalAnchor: Anchor {
        switch self {
        case .rightHalf, .topRight, .bottomRight, .rightThird, .rightTwoThirds: return .trailing
        case .centerThird, .center: return .center
        default: return .leading
        }
    }

    public var verticalAnchor: Anchor {
        switch self {
        case .bottomHalf, .bottomLeft, .bottomRight: return .trailing
        case .center: return .center
        default: return .leading
        }
    }
}

public enum LayoutEngine {
    /// Target frame for a zone. `gap` is applied at outer edges and split
    /// between neighbouring zones so all gaps look equal. Edges are rounded
    /// independently so adjacent zones share an exact boundary.
    public static func frame(for zone: SnapZone, in visible: CGRect, gap: CGFloat = 0) -> CGRect {
        let u = zone.unitRect
        if zone == .center {
            return CGRect(x: (visible.minX + u.minX * visible.width).rounded(),
                          y: (visible.minY + u.minY * visible.height).rounded(),
                          width: (u.width * visible.width).rounded(),
                          height: (u.height * visible.height).rounded())
        }
        return frame(unit: u, in: visible, gap: gap)
    }

    /// Frame for any unit rect (used by Düzen paneli layouts), same gap rules.
    public static func frame(unit u: CGRect, in visible: CGRect, gap: CGFloat = 0) -> CGRect {
        let outer = visible.insetBy(dx: gap, dy: gap)
        let half = gap / 2
        var x0 = outer.minX + u.minX * outer.width
        var x1 = outer.minX + u.maxX * outer.width
        var y0 = outer.minY + u.minY * outer.height
        var y1 = outer.minY + u.maxY * outer.height
        if u.minX > 0.001 { x0 += half }
        if u.maxX < 0.999 { x1 -= half }
        if u.minY > 0.001 { y0 += half }
        if u.maxY < 0.999 { y1 -= half }
        let rx0 = x0.rounded(), rx1 = x1.rounded(), ry0 = y0.rounded(), ry1 = y1.rounded()
        return CGRect(x: rx0, y: ry0, width: rx1 - rx0, height: ry1 - ry0)
    }

    /// Where to put a window whose achieved size differs from the target
    /// (minimum-size constraints): keep it glued to the zone's anchor side and
    /// inside the visible frame when it fits.
    public static func anchoredOrigin(for size: CGSize, target: CGRect, zone: SnapZone, visible: CGRect) -> CGPoint {
        var x: CGFloat
        switch zone.horizontalAnchor {
        case .leading: x = target.minX
        case .center: x = target.midX - size.width / 2
        case .trailing: x = target.maxX - size.width
        }
        var y: CGFloat
        switch zone.verticalAnchor {
        case .leading: y = target.minY
        case .center: y = target.midY - size.height / 2
        case .trailing: y = target.maxY - size.height
        }
        if size.width <= visible.width { x = min(max(x, visible.minX), visible.maxX - size.width) }
        if size.height <= visible.height { y = min(max(y, visible.minY), visible.maxY - size.height) }
        return CGPoint(x: x.rounded(), y: y.rounded())
    }
}
