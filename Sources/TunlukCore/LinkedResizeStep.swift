import Foundation
import CoreGraphics

public protocol WindowWriting {
    func setPosition(_ position: CGPoint) -> Bool
    func setSize(_ size: CGSize) -> Bool
}

public protocol LinkedNeighbor {
    associatedtype Window: WindowWriting
    var window: Window { get }
    var last: CGRect { get set }
}

public enum LinkedResizeStep {
    public static func apply<Record: LinkedNeighbor>(_ neighbors: [Record],
                                                     target: (Record) -> CGRect) -> [Record] {
        neighbors.map { neighbor in
            let frame = target(neighbor)
            let last = neighbor.last
            guard !Geometry.isNear(frame, last, tolerance: 0.5) else { return neighbor }
            let positioned = frame.origin == last.origin || neighbor.window.setPosition(frame.origin)
            let sized = neighbor.window.setSize(frame.size)
            var updated = neighbor
            updated.last = LinkWrite.updated(last: last, target: frame, positioned: positioned, sized: sized)
            return updated
        }
    }
}
