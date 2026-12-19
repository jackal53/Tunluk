import Foundation
import CoreGraphics

/// "Sticky display edge": a soft barrier on the seam between two displays, active only during a window drag.
/// Pure logic (no AppKit): the event tap feeds it cursor events and applies the answer.

public struct EdgeBarrierConfig: Equatable, Sendable {
    /// Above this speed (pt/s) at the moment the seam is reached the cursor passes straight through.
    public var fastSpeed: CGFloat = 1200
    /// How long the barrier holds; after that the next push toward the other display releases it.
    public var holdDuration: TimeInterval = 0.3
    /// Accumulated mouse travel toward the other display that breaks the barrier early.
    public var pushThrough: CGFloat = 80
    /// Travel back (away from the seam) that ends the hold without crossing.
    public var backOff: CGFloat = 12
    /// The held cursor sits this far inside the source display.
    public var inset: CGFloat = 1
    /// On release the cursor is placed this far inside the target display.
    public var overshoot: CGFloat = 2
    public init() {}
}

public enum EdgeBarrierAction: Equatable, Sendable {
    /// Leave the event alone.
    case pass
    /// Keep the cursor at this point (event location is rewritten to it).
    case hold(CGPoint)
    /// The barrier opened: place the cursor here (just inside the other display) and continue normally.
    case release(CGPoint)
}

/// The shared border between two displays, as a directed crossing `from` -> `to`.
public struct EdgeSeam: Equatable, Sendable {
    public let from: UInt32
    public let to: UInt32
    /// true: a vertical border (x = coordinate, crossing moves in x); false: horizontal (y = coordinate).
    public let vertical: Bool
    public let coordinate: CGFloat
    /// +1 when the crossing moves toward larger coordinates, -1 otherwise.
    public let sign: CGFloat
    /// Overlap of the two displays along the border (the only part where a neighbour exists).
    public let range: ClosedRange<CGFloat>

    func across(_ p: CGPoint) -> CGFloat { vertical ? p.x : p.y }
    func along(_ p: CGPoint) -> CGFloat { vertical ? p.y : p.x }
    func acrossDelta(_ d: CGVector) -> CGFloat { vertical ? d.dx : d.dy }
    func alongDelta(_ d: CGVector) -> CGFloat { vertical ? d.dy : d.dx }
    func point(across a: CGFloat, along l: CGFloat) -> CGPoint { vertical ? CGPoint(x: a, y: l) : CGPoint(x: l, y: a) }

    /// All directed seams (both directions per shared border). Borders with < 2 pt overlap are ignored.
    public static func seams(in displays: [DisplayInfo]) -> [EdgeSeam] {
        var out: [EdgeSeam] = []
        for a in displays {
            for b in displays where a.id != b.id {
                let fa = a.frame, fb = b.frame
                if abs(fa.maxX - fb.minX) <= 1 {            // b is right of a
                    let lo = max(fa.minY, fb.minY), hi = min(fa.maxY, fb.maxY)
                    if hi - lo >= 2 { out.append(EdgeSeam(from: a.id, to: b.id, vertical: true, coordinate: fa.maxX, sign: 1, range: lo...hi)) }
                }
                if abs(fa.minX - fb.maxX) <= 1 {            // b is left of a
                    let lo = max(fa.minY, fb.minY), hi = min(fa.maxY, fb.maxY)
                    if hi - lo >= 2 { out.append(EdgeSeam(from: a.id, to: b.id, vertical: true, coordinate: fa.minX, sign: -1, range: lo...hi)) }
                }
                if abs(fa.maxY - fb.minY) <= 1 {            // b is below a (y grows downward)
                    let lo = max(fa.minX, fb.minX), hi = min(fa.maxX, fb.maxX)
                    if hi - lo >= 2 { out.append(EdgeSeam(from: a.id, to: b.id, vertical: false, coordinate: fa.maxY, sign: 1, range: lo...hi)) }
                }
                if abs(fa.minY - fb.maxY) <= 1 {            // b is above a
                    let lo = max(fa.minX, fb.minX), hi = min(fa.maxX, fb.maxX)
                    if hi - lo >= 2 { out.append(EdgeSeam(from: a.id, to: b.id, vertical: false, coordinate: fa.minY, sign: -1, range: lo...hi)) }
                }
            }
        }
        return out
    }
}

public struct EdgeBarrier: Sendable {
    public var config: EdgeBarrierConfig
    private var displays: [DisplayInfo] = []
    private var seams: [EdgeSeam] = []
    private var last: CGPoint?

    private struct Hold: Sendable {
        let seam: EdgeSeam
        let start: TimeInterval
        var push: CGFloat
        var along: CGFloat
    }
    private var hold: Hold?

    public init(config: EdgeBarrierConfig = EdgeBarrierConfig()) { self.config = config }

    public var isHolding: Bool { hold != nil }

    public mutating func setDisplays(_ d: [DisplayInfo]) {
        displays = d
        seams = EdgeSeam.seams(in: d)
        hold = nil
        last = nil
    }

    public mutating func reset() {
        hold = nil
        last = nil
    }

    /// - point: event location (global top-left space); delta: raw mouse delta of the event;
    ///   time: seconds; speed: smoothed cursor speed in pt/s.
    public mutating func feed(point p: CGPoint, delta: CGVector, time: TimeInterval, speed: CGFloat) -> EdgeBarrierAction {
        if var h = hold {
            let s = h.seam
            h.push += s.acrossDelta(delta) * s.sign
            h.along += s.alongDelta(delta)
            // Slid off the overlapping part of the border, or backed away from it: no barrier any more.
            if !s.range.contains(h.along) || h.push <= -config.backOff {
                hold = nil
                last = p
                return .pass
            }
            let toward = s.acrossDelta(delta) * s.sign
            if h.push >= config.pushThrough || (time - h.start >= config.holdDuration && toward > 0) {
                hold = nil
                let rp = s.point(across: s.coordinate + s.sign * config.overshoot, along: h.along)
                last = rp
                return .release(rp)
            }
            hold = h
            let hp = s.point(across: s.coordinate - s.sign * config.inset, along: h.along)
            last = hp
            return .hold(hp)
        }

        defer { if hold == nil { last = p } }
        guard let l = last,
              let a = Geometry.display(at: l, in: displays), let b = Geometry.display(at: p, in: displays), a.id != b.id,
              let s = seams.first(where: { $0.from == a.id && $0.to == b.id }) else { return .pass }
        // Where the movement crossed the border.
        let la = s.across(l), pa = s.across(p)
        let t: CGFloat = pa == la ? 1 : min(max((s.coordinate - la) / (pa - la), 0), 1)
        let crossAlong = s.along(l) + (s.along(p) - s.along(l)) * t
        guard s.range.contains(crossAlong), speed <= config.fastSpeed else { return .pass }
        let h = Hold(seam: s, start: time, push: max(0, (pa - s.coordinate) * s.sign), along: crossAlong)
        hold = h
        let hp = s.point(across: s.coordinate - s.sign * config.inset, along: crossAlong)
        last = hp
        return .hold(hp)
    }
}
