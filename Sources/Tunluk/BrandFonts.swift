import AppKit
import SwiftUI

/// All text uses the system font; the "Tunluk" wordmark is the system font, semibold.
enum BrandFont {
    static func register() {}
    static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    static func nativeText(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: .medium) }
    static func nativeWordmark(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: .semibold) }
    static func wordmark(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold) }
}
