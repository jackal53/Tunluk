// Draws the app icon and writes the PNG sizes iconutil expects.
// Usage: swift scripts/make_icon.swift <out.iconset>
//        iconutil -c icns <out.iconset> -o Resources/AppIcon.icns
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rounded(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
}

/// Everything is laid out on a 1024 pt canvas and scaled to the pixel size.
func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform()
    t.scale(by: CGFloat(px) / 1024)
    t.concat()

    // macOS icon grid: 824 pt body centred on the 1024 pt canvas.
    let body = rounded(NSRect(x: 100, y: 100, width: 824, height: 824), 186)
    NSGradient(starting: NSColor(srgbRed: 0.04, green: 0.25, blue: 0.72, alpha: 1),
               ending: NSColor(srgbRed: 0.22, green: 0.64, blue: 0.99, alpha: 1))!.draw(in: body, angle: 90)

    // Snap layout: one wide pane on the left, two stacked panes on the right.
    func pane(_ r: NSRect, _ alpha: CGFloat) {
        NSColor.white.withAlphaComponent(alpha).setFill()
        rounded(r, 44).fill()
    }
    pane(NSRect(x: 212, y: 252, width: 322, height: 520), 1.00)
    pane(NSRect(x: 566, y: 528, width: 246, height: 244), 0.72)
    pane(NSRect(x: 566, y: 252, width: 246, height: 244), 0.46)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
