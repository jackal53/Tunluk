import Foundation
import CoreGraphics

/// Behaviours that depend on *other* windows:
/// filling the space next to an already snapped window, and resizing two
/// side-by-side windows together by dragging their shared border.
public enum Neighbors {
    /// When a half zone is requested and the opposite side is already covered by
    /// a full-height window flush with the screen edge (e.g. a 30 % window on the
    /// left), return the remaining space (70 %) instead of a plain half.
    /// `others` must be front-to-back; the window actually visible at the
    /// opposite edge decides.
    public static func fillRemaining(zone: SnapZone, visible v: CGRect, gap: CGFloat,
                                     others: [CGRect], tolerance t: CGFloat = 6) -> CGRect? {
        guard zone == .leftHalf || zone == .rightHalf else { return nil }
        let outer = v.insetBy(dx: gap, dy: gap)
        let probe = CGPoint(x: zone == .rightHalf ? outer.minX + 10 : outer.maxX - 10, y: outer.midY)
        guard let o = others.first(where: {
            $0.contains(probe) && abs($0.minY - outer.minY) <= t && abs($0.maxY - outer.maxY) <= t
                && $0.width >= v.width * 0.15 && $0.width <= v.width * 0.85
        }) else { return nil }
        if zone == .rightHalf, abs(o.minX - outer.minX) <= t {
            let x0 = (o.maxX + gap).rounded()
            return CGRect(x: x0, y: outer.minY, width: outer.maxX - x0, height: outer.height)
        }
        if zone == .leftHalf, abs(o.maxX - outer.maxX) <= t {
            let x1 = (o.minX - gap).rounded()
            return CGRect(x: outer.minX, y: outer.minY, width: x1 - outer.minX, height: outer.height)
        }
        return nil
    }

    /// Windows touching `a` along one of its edges (within `gap` ± tolerance)
    /// and overlapping it by at least half of the shorter side.
    /// With `region`, candidates whose centre lies outside it (e.g. on another
    /// display) are ignored; returned indices still refer to `candidates`.
    public static func adjacent(to a: CGRect, candidates: [CGRect], gap: CGFloat,
                                tolerance t: CGFloat = 6, region: CGRect? = nil) -> [(index: Int, edge: Edge)] {
        func vOverlap(_ c: CGRect) -> CGFloat { min(a.maxY, c.maxY) - max(a.minY, c.minY) }
        func hOverlap(_ c: CGRect) -> CGFloat { min(a.maxX, c.maxX) - max(a.minX, c.minX) }
        var out: [(index: Int, edge: Edge)] = []
        for (i, c) in candidates.enumerated() {
            if let region, !region.contains(CGPoint(x: c.midX, y: c.midY)) { continue }
            let vOK = vOverlap(c) >= 0.5 * min(a.height, c.height)
            let hOK = hOverlap(c) >= 0.5 * min(a.width, c.width)
            if vOK, abs(c.minX - (a.maxX + gap)) <= t { out.append((index: i, edge: Edge.right)) }
            else if vOK, abs(c.maxX - (a.minX - gap)) <= t { out.append((index: i, edge: Edge.left)) }
            else if hOK, abs(c.minY - (a.maxY + gap)) <= t { out.append((index: i, edge: Edge.bottom)) }
            else if hOK, abs(c.maxY - (a.minY - gap)) <= t { out.append((index: i, edge: Edge.top)) }
        }
        return out
    }

    /// New frame for a neighbour on `edge` of the window being resized, keeping
    /// the neighbour's far edge fixed. At the initial border, preserve its exact starting frame.
    public static func linkedFrame(neighbor n: CGRect, edge: Edge, initialA: CGRect, currentA a: CGRect,
                                   gap: CGFloat, minSize: CGFloat = 120) -> CGRect {
        switch edge {
        case .right:
            guard a.maxX != initialA.maxX else { return n }
            let x0 = min(a.maxX + gap, n.maxX - minSize)
            return CGRect(x: x0, y: n.minY, width: n.maxX - x0, height: n.height)
        case .left:
            guard a.minX != initialA.minX else { return n }
            let x1 = max(a.minX - gap, n.minX + minSize)
            return CGRect(x: n.minX, y: n.minY, width: x1 - n.minX, height: n.height)
        case .bottom:
            guard a.maxY != initialA.maxY else { return n }
            let y0 = min(a.maxY + gap, n.maxY - minSize)
            return CGRect(x: n.minX, y: y0, width: n.width, height: n.maxY - y0)
        case .top:
            guard a.minY != initialA.minY else { return n }
            let y1 = max(a.minY - gap, n.minY + minSize)
            return CGRect(x: n.minX, y: n.minY, width: n.width, height: y1 - n.minY)
        }
    }
}
