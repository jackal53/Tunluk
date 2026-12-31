import Foundation
import CoreGraphics

/// Math for middle-button scrolling: how far the pointer is from where the button went down decides the speed.
public enum MiddleScrollLogic {
    /// Use one display interval even when callbacks were skipped. Reject isolated
    /// long intervals, but adapt gradually if the display settles at a lower rate.
    public struct Cadence {
        private var period: Double
        private var delayed = false

        public init(fps: Double) {
            period = 1 / max(30, fps)
        }

        public mutating func step(elapsed: Double, interval: Double? = nil) -> Double {
            guard elapsed > 0 else { return 0 }
            // The fallback timer has a fixed requested rate. Scheduling jitter
            // must not train the display estimator, even while the button is idle.
            guard let frame = interval else {
                return elapsed <= period * 1.25 ? elapsed : period
            }
            let sample = min(frame > 0 ? frame : elapsed, 1.0 / 30)
            if sample > period * 1.25 {
                if delayed { period *= 1.12 }
                delayed = true
                return period
            }
            delayed = false
            // A new, faster display interval must bound the very next frame.
            if sample < period * 0.80 {
                period = sample
            } else {
                period += (sample - period) * 0.25
            }
            return sample
        }
    }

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

    /// Sample the boost at the middle of each interval, including the first
    /// interval after starting or reversing. A full-frame delay costs more
    /// distance at 60 Hz than at 165 Hz.
    public struct VerticalRamp {
        public private(set) var heading: CGFloat = 0
        private var held: Double = 0

        public init() {}

        public mutating func speed(offset: CGFloat, dt: Double) -> CGFloat {
            let side: CGFloat = abs(offset) > MiddleScrollLogic.deadZone ? (offset < 0 ? -1 : 1) : 0
            if side != heading { held = 0 }
            heading = side
            guard side != 0 else { return 0 }
            let duration = max(0, dt)
            let midpoint = held + duration / 2
            held = min(MiddleScrollLogic.rampTime, held + duration)
            return MiddleScrollLogic.speed(offset: offset, held: midpoint)
        }
    }

    /// Exponential approach, independent of the frame rate.
    public static func ease(_ current: CGFloat, to target: CGFloat, dt: Double, tau: Double) -> CGFloat {
        current + (target - current) * CGFloat(1 - exp(-dt / tau))
    }

    /// Integrate the whole exponential velocity curve over the frame. Sampling
    /// its endpoint instead makes distance depend on how the frame was split.
    public static func advance(_ velocity: inout CGFloat, target: CGFloat, dt: Double, gliding: Bool) -> CGFloat {
        guard dt > 0 else { return 0 }
        let start = velocity
        let brakeTime = 0.032
        let reversing = target * start < 0
        if reversing && !gliding {
            // Switch from braking to acceleration at zero velocity, even mid-frame.
            let crossing = brakeTime * log1p(Double(abs(start / target)))
            if crossing <= dt {
                let distance = target * CGFloat(crossing) + start * CGFloat(brakeTime)
                velocity = 0
                return distance + advance(&velocity, target: target, dt: dt - crossing, gliding: false)
            }
        }
        let braking = reversing || abs(target) < abs(start)
        let tau = gliding ? 0.12 : (braking ? brakeTime : 0.055)
        velocity = ease(start, to: target, dt: dt, tau: tau)
        return target * CGFloat(dt) + (start - velocity) * CGFloat(tau)
    }

    /// Splits off the whole points to emit and keeps the fraction for the next frame.
    public static func take(_ remainder: inout CGFloat, adding delta: CGFloat) -> Int32 {
        remainder += delta
        let whole = remainder.rounded(.towardZero)
        remainder -= whole
        return Int32(whole)
    }
}
