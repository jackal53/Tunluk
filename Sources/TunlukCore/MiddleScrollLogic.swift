import Foundation
import CoreGraphics

/// Math for middle-button scrolling: how far the pointer is from where the button went down decides the speed.
public enum MiddleScrollLogic {
    /// Movement below this is still a normal middle click.
    public static let deadZone: CGFloat = 8
    public static let maxSpeed: CGFloat = 12000
    /// Holding the pointer away keeps speeding up, to this multiple after `rampTime` seconds.
    public static let maxBoost: CGFloat = 2
    public static let rampTime: Double = 2

    public static func isDrag(dx: CGFloat, dy: CGFloat) -> Bool { max(abs(dx), abs(dy)) > deadZone }

    public static func boost(held: Double) -> CGFloat {
        1 + (maxBoost - 1) * CGFloat(min(max(held / rampTime, 0), 1))
    }

    /// Points per second for one axis: proportional to the distance, plus a part that grows faster further out.
    public static func speed(offset: CGFloat, held: Double = 0) -> CGFloat {
        let d = abs(offset) - deadZone
        guard d > 0 else { return 0 }
        return (offset < 0 ? -1 : 1) * min((d * 8 + d * d * 0.05) * boost(held: held), maxSpeed)
    }

    /// Exponential approach, independent of the frame rate.
    public static func ease(_ current: CGFloat, to target: CGFloat, dt: Double, tau: Double) -> CGFloat {
        current + (target - current) * CGFloat(1 - exp(-dt / tau))
    }

    /// Splits off the whole points to emit and keeps the fraction for the next frame.
    public static func take(_ remainder: inout CGFloat, adding delta: CGFloat) -> Int32 {
        remainder += delta
        let whole = remainder.rounded(.towardZero)
        remainder -= whole
        return Int32(whole)
    }
}
