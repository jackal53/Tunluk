import Foundation
import CoreGraphics

public enum Edge: CaseIterable, Hashable, Sendable { case left, right, top, bottom }

/// Tunable thresholds. All values are prototype parameters to be tuned by
/// hands-on testing.
public struct EdgeConfig: Equatable, Sendable {
    /// Enter distance from an outer screen edge ("snap before reaching the edge").
    public var triggerDistance: CGFloat = 30
    /// Hysteresis: an active zone stays until the cursor is this far from its edge.
    public var releaseDistance: CGFloat = 45
    /// Along an edge, how close to a corner turns a half into a quarter.
    public var cornerSpan: CGFloat = 80
    public var cornerRelease: CGFloat = 110
    /// Edges shared with another display: the cursor can cross them, so the
    /// controller additionally requires a short dwell. The band must be wide
    /// enough to stop in: macOS lets the pointer pass straight to the next screen.
    public var sharedEdgeMargin: CGFloat = 30
    public var sharedEdgeRelease: CGFloat = 45
    /// Adaptive mode (experimental, off by default).
    public var adaptive: Bool = false
    public var fastTriggerDistance: CGFloat = 45
    public var preciseTriggerDistance: CGFloat = 15
    public var fastSpeed: CGFloat = 1500   // pt/s toward the edge
    public var slowSpeed: CGFloat = 200    // pt/s overall
    public var bottomEdgeSnaps: Bool = true
    public var topEdgeZone: SnapZone = .maximize

    public init() {}
}

public struct Detection: Equatable, Sendable {
    public let zone: SnapZone
    public let displayID: UInt32
    /// True when the zone was reached through an edge shared with another display.
    public let viaSharedEdge: Bool

    public init(zone: SnapZone, displayID: UInt32, viaSharedEdge: Bool) {
        self.zone = zone
        self.displayID = displayID
        self.viaSharedEdge = viaSharedEdge
    }
}

public struct EdgeDetector: Sendable {
    public var config: EdgeConfig

    public init(config: EdgeConfig = EdgeConfig()) { self.config = config }

    public static func edges(of zone: SnapZone) -> Set<Edge> {
        switch zone {
        case .leftHalf: return [.left]
        case .rightHalf: return [.right]
        case .maximize, .topHalf: return [.top]
        case .bottomHalf, .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds: return [.bottom]
        case .topLeft: return [.top, .left]
        case .topRight: return [.top, .right]
        case .bottomLeft: return [.bottom, .left]
        case .bottomRight: return [.bottom, .right]
        default: return []
        }
    }

    /// Bottom edge: the outer thirds snap to that third; sliding
    /// from an outer third into the middle widens it to two thirds.
    static func bottomThird(x: CGFloat, in f: CGRect, previous: SnapZone?) -> SnapZone {
        let third = f.width / 3
        if x < f.minX + third { return .leftThird }
        if x > f.maxX - third { return .rightThird }
        switch previous {
        case .leftThird, .leftTwoThirds: return .leftTwoThirds
        case .rightThird, .rightTwoThirds: return .rightTwoThirds
        default: return .centerThird
        }
    }

    static func speedToward(_ e: Edge, _ v: CGVector) -> CGFloat {
        switch e {
        case .left: return -v.dx
        case .right: return v.dx
        case .top: return -v.dy
        case .bottom: return v.dy
        }
    }

    /// Pure function: cursor + motion + displays + currently shown zone -> zone.
    public func detect(point p: CGPoint, velocity v: CGVector = .zero,
                       displays: [DisplayInfo], current: Detection?) -> Detection? {
        guard let d = Geometry.display(at: p, in: displays) else { return nil }
        let f = d.frame
        let others = displays.filter { $0.id != d.id }

        var shared: [Edge: Bool] = [:]
        shared[.left] = others.contains { abs($0.frame.maxX - f.minX) <= 1 && p.y >= $0.frame.minY && p.y <= $0.frame.maxY }
        shared[.right] = others.contains { abs($0.frame.minX - f.maxX) <= 1 && p.y >= $0.frame.minY && p.y <= $0.frame.maxY }
        shared[.top] = others.contains { abs($0.frame.maxY - f.minY) <= 1 && p.x >= $0.frame.minX && p.x <= $0.frame.maxX }
        shared[.bottom] = others.contains { abs($0.frame.minY - f.maxY) <= 1 && p.x >= $0.frame.minX && p.x <= $0.frame.maxX }

        let active: SnapZone? = (current?.displayID == d.id) ? current?.zone : nil
        let held: Set<Edge> = active.map(Self.edges(of:)) ?? []

        let dist: [Edge: CGFloat] = [
            .left: p.x - f.minX, .right: f.maxX - p.x,
            .top: p.y - f.minY, .bottom: f.maxY - p.y
        ]

        func trigger(_ e: Edge) -> CGFloat {
            guard config.adaptive else { return config.triggerDistance }
            let toward = Self.speedToward(e, v)
            let speed = (v.dx * v.dx + v.dy * v.dy).squareRoot()
            if toward >= config.fastSpeed { return config.fastTriggerDistance }
            if speed <= config.slowSpeed { return config.preciseTriggerDistance }
            return config.triggerDistance
        }

        func near(_ e: Edge) -> Bool {
            let isHeld = held.contains(e)
            let threshold: CGFloat
            if shared[e] == true {
                threshold = isHeld ? config.sharedEdgeRelease : config.sharedEdgeMargin
            } else if isHeld {
                threshold = max(config.releaseDistance, trigger(e))
            } else {
                // Adaptive: an edge the cursor is quickly leaving can't be entered.
                if config.adaptive, Self.speedToward(e, v) < -config.slowSpeed { return false }
                threshold = trigger(e)
            }
            return dist[e]! <= threshold
        }

        let span = (active?.isCorner ?? false) ? config.cornerRelease : config.cornerSpan
        var zone: SnapZone?
        var used: Edge?

        if near(.left) {
            used = .left
            zone = dist[.top]! <= span ? SnapZone.topLeft : (dist[.bottom]! <= span ? SnapZone.bottomLeft : SnapZone.leftHalf)
        } else if near(.right) {
            used = .right
            zone = dist[.top]! <= span ? SnapZone.topRight : (dist[.bottom]! <= span ? SnapZone.bottomRight : SnapZone.rightHalf)
        } else if near(.top) {
            used = .top
            zone = dist[.left]! <= span ? SnapZone.topLeft : (dist[.right]! <= span ? SnapZone.topRight : config.topEdgeZone)
        } else if near(.bottom) {
            used = .bottom
            if dist[.left]! <= span { zone = .bottomLeft }
            else if dist[.right]! <= span { zone = .bottomRight }
            else if config.bottomEdgeSnaps { zone = Self.bottomThird(x: p.x, in: f, previous: active) }
        }

        guard let z = zone, let e = used else { return nil }
        // Vertically stacked displays: the top/bottom seam is where the user
        // crosses over, so the middle maximize / bottom-third zones never
        // trigger there (corners still do).
        if shared[e] == true, e == .top || e == .bottom, !z.isCorner { return nil }
        return Detection(zone: z, displayID: d.id, viaSharedEdge: shared[e] == true)
    }
}

/// Exponentially smoothed cursor velocity in points per second.
public struct VelocityTracker: Sendable {
    private var lastPoint: CGPoint?
    private var lastTime: TimeInterval = 0
    public private(set) var velocity: CGVector = .zero
    public var smoothing: CGFloat = 0.35

    public init() {}

    public mutating func reset() {
        lastPoint = nil
        velocity = .zero
    }

    public mutating func add(_ p: CGPoint, at t: TimeInterval) {
        defer { lastPoint = p; lastTime = t }
        guard let lp = lastPoint else { return }
        let dt = t - lastTime
        guard dt > 0.0005 else { return }
        if dt > 0.15 { velocity = .zero; return }   // stale sample (pause)
        let inst = CGVector(dx: (p.x - lp.x) / CGFloat(dt), dy: (p.y - lp.y) / CGFloat(dt))
        velocity = CGVector(dx: velocity.dx + smoothing * (inst.dx - velocity.dx),
                            dy: velocity.dy + smoothing * (inst.dy - velocity.dy))
    }
}
