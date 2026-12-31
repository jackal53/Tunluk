import Foundation
import CoreGraphics

/// Outcome of one accessibility request.
public enum WriteResult: Equatable {
    case applied
    /// The app answered and said no (or could not do this one thing).
    case refused
    /// No answer in time: every further request would block the main thread again.
    case unresponsive
    /// The window element no longer exists.
    case gone

    public init(axCode: Int32) {
        switch axCode {
        case 0: self = .applied                 // AXError.success
        case -25204: self = .unresponsive       // AXError.cannotComplete (includes timeouts)
        case -25202: self = .gone               // AXError.invalidUIElement
        default: self = .refused
        }
    }
}

public protocol WindowWriting {
    func setPosition(_ position: CGPoint) -> Bool
    func setSize(_ size: CGSize) -> Bool
    func writePosition(_ position: CGPoint) -> WriteResult
    func writeSize(_ size: CGSize) -> WriteResult
}

public extension WindowWriting {
    func writePosition(_ position: CGPoint) -> WriteResult { setPosition(position) ? .applied : .refused }
    func writeSize(_ size: CGSize) -> WriteResult { setSize(size) ? .applied : .refused }
}

/// Why a neighbour is no longer written to.
public enum NeighborLoss: Equatable {
    /// Only this window is gone; its app may be fine.
    case gone
    /// The whole app stopped answering. `late` is where the window ends up if the unanswered write lands after all.
    case unresponsive(late: CGRect)
}

/// Gives up on a placement once two passes in a row went unanswered.
public struct StallCounter {
    private var stalled = false
    public init() {}
    public mutating func giveUp(unanswered: Bool) -> Bool {
        defer { stalled = unanswered }
        return unanswered && stalled
    }
}

public protocol LinkedNeighbor {
    associatedtype Window: WindowWriting
    var window: Window { get }
    var last: CGRect { get set }
    var pid: Int32 { get }
    /// Set once the neighbour can no longer be written to.
    var loss: NeighborLoss? { get set }
}

public enum LinkedResizeStep {
    /// After this many unanswered requests the rest of the step waits for the next one.
    static let unresponsivePerStep = 2

    public static func apply<Record: LinkedNeighbor>(_ neighbors: [Record],
                                                     target: (Record) -> CGRect) -> [Record] {
        var result = neighbors
        var unanswered = 0
        for i in result.indices {
            let neighbor = result[i]
            guard neighbor.loss == nil else { continue }
            let frame = target(neighbor)
            let last = neighbor.last
            guard !Geometry.isNear(frame, last, tolerance: 0.5) else { continue }
            let position = frame.origin == last.origin ? .applied : neighbor.window.writePosition(frame.origin)
            var size: WriteResult?
            if position == .applied || position == .refused { size = neighbor.window.writeSize(frame.size) }
            result[i].last = LinkWrite.updated(last: last, target: frame,
                                               positioned: position == .applied, sized: size == .applied)
            if position == .unresponsive || size == .unresponsive {
                // The whole process is stuck, not just this window.
                let late = position == .unresponsive ? CGRect(origin: frame.origin, size: last.size)
                    : CGRect(origin: result[i].last.origin, size: frame.size)
                result[i].loss = .unresponsive(late: late)
                for j in result.indices where result[j].pid == neighbor.pid && result[j].loss == nil {
                    result[j].loss = .unresponsive(late: result[j].last)
                }
                unanswered += 1
                if unanswered == unresponsivePerStep { break }
            } else if position == .gone || size == .gone {
                result[i].loss = .gone
            }
        }
        return result
    }

    /// Whether a snap record written at the end of a drag should follow a write that landed afterwards.
    /// `stored` differing from `recorded` means something newer owns the record.
    public static func adoptsLateWrite(server: CGRect, stored: CGRect, recorded: CGRect, late: CGRect) -> Bool {
        stored == recorded && !Geometry.isNear(server, recorded) && Geometry.isNear(server, late)
    }

    /// End of drag: the frame to remember for each neighbour, and the apps that do not answer.
    /// `server` is the window server's view (never blocks); nil leaves the neighbour out.
    /// A stuck app is not asked through `read` again, so `server` stands in for it.
    public static func settle<Record: LinkedNeighbor>(
        _ neighbors: [Record], server: (Record) -> CGRect?,
        read: (Record) -> (frame: CGRect?, result: WriteResult)
    ) -> (frames: [(Record, CGRect)], unresponsive: Set<Int32>) {
        var hung = Set(neighbors.filter { $0.loss != nil && $0.loss != .gone }.map { $0.pid })
        var frames: [(Record, CGRect)] = []
        for neighbor in neighbors {
            guard let onScreen = server(neighbor) else { continue }
            var actual: CGRect? = onScreen
            if neighbor.loss == nil, !hung.contains(neighbor.pid) {
                let answer = read(neighbor)
                if answer.result == .unresponsive { hung.insert(neighbor.pid) }
                else { actual = answer.frame }
            }
            if let actual { frames.append((neighbor, actual)) }
        }
        return (frames, hung)
    }
}
