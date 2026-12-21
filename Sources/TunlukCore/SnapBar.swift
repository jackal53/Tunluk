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

/// Justified-rows card layout (photo-gallery style) for the placement-assist window picker.
/// Frames are in a top-left origin (y grows downward) space of `size`, in input order.
/// Each card = thumbnail (window aspect) + `insetX` horizontal chrome + `extraHeight` vertical chrome (label etc.).
public extension PlacementAssistLayout {
    static func clampedAspect(_ value: CGFloat) -> CGFloat {
        guard value.isFinite, value > 0 else { return 1.6 }
        return min(2.5, max(0.5, value))
    }

    static func justifiedRows(in size: CGSize, aspects raw: [CGFloat], gap: CGFloat, insetX: CGFloat,
                              extraHeight: CGFloat, maxThumbHeight: CGFloat) -> [CGRect] {
        let n = raw.count
        guard n > 0, size.width > 0, size.height > 0 else { return [] }
        let a = raw.map(clampedAspect)
        let W = size.width, H = size.height
        let cap = max(1, maxThumbHeight)
        var prefix = [CGFloat](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + a[i] }
        // Thumbnail height that makes cards [i, j) fill the width exactly.
        func stretched(_ i: Int, _ j: Int) -> CGFloat {
            let k = CGFloat(j - i)
            let free = W - (k - 1) * gap - k * insetX
            return free > 1 ? free / (prefix[j] - prefix[i]) : 0
        }
        // dp[k][j]: first j cards in k full rows, minimizing the tallest row (balanced rows).
        let inf = CGFloat.infinity
        var dp = [[CGFloat]](repeating: [CGFloat](repeating: inf, count: n + 1), count: n + 1)
        var choice = [[Int]](repeating: [Int](repeating: 0, count: n + 1), count: n + 1)
        dp[0][0] = 0
        if n >= 1 {
            for k in 1...n {
                for j in k...n {
                    for m in (k - 1)..<j where dp[k - 1][m] < inf {
                        let h = stretched(m, j)
                        guard h > 0 else { continue }
                        let v = max(dp[k - 1][m], h)
                        if v < dp[k][j] { dp[k][j] = v; choice[k][j] = m }
                    }
                }
            }
        }
        func partition(rows k: Int, upTo j: Int) -> [Range<Int>] {
            var out: [Range<Int>] = []
            var end = j
            for r in stride(from: k, to: 0, by: -1) { let m = choice[r][end]; out.append(m..<end); end = m }
            return out.reversed()
        }
        func heights(_ rows: [Range<Int>]) -> [CGFloat] {
            var hs: [CGFloat] = []
            for (idx, r) in rows.enumerated() {
                var h = min(stretched(r.lowerBound, r.upperBound), cap)
                if idx == rows.count - 1, idx > 0 { h = min(h, hs[idx - 1]) }
                hs.append(h)
            }
            return hs
        }
        func total(_ hs: [CGFloat]) -> CGFloat { hs.reduce(0, +) + CGFloat(hs.count) * extraHeight + CGFloat(hs.count - 1) * gap }
        func area(_ rows: [Range<Int>], _ hs: [CGFloat]) -> CGFloat {
            zip(rows, hs).reduce(0) { acc, p in acc + (prefix[p.0.upperBound] - prefix[p.0.lowerBound]) * p.1 * p.1 }
        }
        var best: (rows: [Range<Int>], hs: [CGFloat], area: CGFloat)?
        var tightest: (rows: [Range<Int>], hs: [CGFloat], total: CGFloat)?
        for r in 1...n {
            for i in (r - 1)..<n {
                var rows: [Range<Int>] = []
                if r > 1 {
                    guard dp[r - 1][i] < inf else { continue }
                    rows = partition(rows: r - 1, upTo: i)
                } else if i != 0 { continue }
                rows.append(i..<n)
                let hs = heights(rows)
                guard hs.allSatisfy({ $0 > 0 }) else { continue }
                let t = total(hs)
                if tightest == nil || t < tightest!.total { tightest = (rows, hs, t) }
                if t <= H + 0.001 {
                    let ar = area(rows, hs)
                    if best == nil || ar > best!.area + 0.001 { best = (rows, hs, ar) }
                }
            }
        }
        var rows: [Range<Int>], hs: [CGFloat]
        if let best { rows = best.rows; hs = best.hs }
        else if let tightest {
            rows = tightest.rows
            // Too many windows: shrink uniformly so everything stays inside the area.
            let fixed = CGFloat(rows.count) * extraHeight + CGFloat(rows.count - 1) * gap
            let sum = tightest.hs.reduce(0, +)
            let s = max(1, H - fixed) / sum
            hs = tightest.hs.map { max(1, $0 * min(1, s)) }
        } else {
            rows = (0..<n).map { $0..<($0 + 1) }
            hs = rows.map { _ in 1 }
        }
        let block = total(hs)
        var y = max(0, (H - block) / 2)
        var frames = [CGRect](repeating: .zero, count: n)
        for (r, h) in zip(rows, hs) {
            let k = CGFloat(r.count)
            let widths = r.map { a[$0] * h + insetX }
            let rowW = widths.reduce(0, +) + (k - 1) * gap
            var x = max(0, (W - rowW) / 2)
            for (idx, i) in r.enumerated() {
                frames[i] = CGRect(x: x, y: y, width: widths[idx], height: h + extraHeight)
                x += widths[idx] + gap
            }
            y += h + extraHeight + gap
        }
        return frames
    }

    /// Up/down: the card in the adjacent row whose horizontal center is closest to the current card's.
    /// Nil when there is no row in that direction.
    static func verticalNeighbor(frames: [CGRect], from current: Int, down: Bool) -> Int? {
        guard frames.indices.contains(current) else { return nil }
        let cur = frames[current]
        let rowsY = frames.map(\.minY).filter { down ? $0 > cur.minY + 0.5 : $0 < cur.minY - 0.5 }
        guard let targetY = down ? rowsY.min() : rowsY.max() else { return nil }
        return frames.indices.filter { abs(frames[$0].minY - targetY) < 0.5 }
            .min { abs(frames[$0].midX - cur.midX) < abs(frames[$1].midX - cur.midX) }
    }
}
