import Foundation

/// Drag lifecycle. `Restoring` and `SnapCommitted` from the spec are
/// instantaneous actions performed on the dragging / mouse-up transitions,
/// so they are not stored states.
public enum DragPhase: Equatable, Sendable {
    case idle
    /// Mouse is down on a normal window; we don't yet know if it is a window move.
    case potentialDrag
    /// The window's origin moved with unchanged size: a real window drag.
    case dragging
    case previewActive(SnapZone)
    /// Esc pressed: no snapping until the button is released.
    case cancelled
}

public struct DragStateMachine: Sendable {
    public private(set) var phase: DragPhase = .idle

    public init() {}

    public var isTracking: Bool {
        switch phase {
        case .dragging, .previewActive: return true
        default: return false
        }
    }

    public mutating func mouseDown(onWindow: Bool) {
        phase = onWindow ? .potentialDrag : .idle
    }

    public mutating func windowDidMove() {
        if phase == .potentialDrag { phase = .dragging }
    }

    /// Size changed (edge resize) or pointer travelled without moving the
    /// window (text selection, slider, tab drag): not ours.
    public mutating func notAWindowDrag() {
        if phase == .potentialDrag { phase = .idle }
    }

    public mutating func zoneChanged(_ zone: SnapZone?) {
        guard isTracking else { return }
        if let z = zone { phase = .previewActive(z) } else { phase = .dragging }
    }

    public mutating func cancel() {
        if isTracking || phase == .potentialDrag { phase = .cancelled }
    }

    /// Returns the zone to commit, if any, and returns to idle.
    public mutating func mouseUp() -> SnapZone? {
        defer { phase = .idle }
        if case .previewActive(let z) = phase { return z }
        return nil
    }

    public mutating func reset() { phase = .idle }
}
