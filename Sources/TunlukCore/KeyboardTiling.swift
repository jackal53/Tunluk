import Foundation

/// Maps macOS's own window-tiling shortcuts (Fn+Control+arrows) to an action.
/// Fn+Control+Left/Right arrive as Home/End (keycodes 115/119) with the Fn flag.
public enum KeyboardTilingAction: Equatable, Sendable {
    case left, right, pairLeft, pairRight
}

public enum KeyboardTiling {
    public static let homeKeyCode: Int64 = 115
    public static let endKeyCode: Int64 = 119

    public static func action(keyCode: Int64, control: Bool, shift: Bool,
                              command: Bool, option: Bool) -> KeyboardTilingAction? {
        guard control, !command, !option else { return nil }
        switch keyCode {
        case homeKeyCode: return shift ? .pairLeft : .left
        case endKeyCode: return shift ? .pairRight : .right
        default: return nil
        }
    }
}
