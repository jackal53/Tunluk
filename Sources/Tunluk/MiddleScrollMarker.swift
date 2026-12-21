import AppKit

/// The badge at the point where the middle button went down: a dark disc with one triangle per direction.
final class MiddleScrollMarkerView: NSView {
    static let size: CGFloat = 40

    /// -1 = up, 1 = down, 0 = neutral (both triangles).
    var direction: CGFloat = 0 {
        didSet {
            guard direction != oldValue else { return }
            wantsLayer = true
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.12
            layer?.add(fade, forKey: "direction")
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let disc = bounds.insetBy(dx: 4, dy: 4)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NSColor(white: 0.09, alpha: 0.92).setFill()
        NSBezierPath(ovalIn: disc).fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor(white: 0.78, alpha: 0.55).setStroke()
        let ring = NSBezierPath(ovalIn: disc.insetBy(dx: 0.5, dy: 0.5))
        ring.lineWidth = 1
        ring.stroke()

        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        if direction == 0 {
            triangle(tip: NSPoint(x: c.x, y: c.y + 11), width: 10, height: 6, up: true, alpha: 0.8)
            triangle(tip: NSPoint(x: c.x, y: c.y - 11), width: 10, height: 6, up: false, alpha: 0.8)
            NSColor(white: 0.9, alpha: 0.9).setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - 1.5, y: c.y - 1.5, width: 3, height: 3)).fill()
        } else {
            let up = direction < 0
            triangle(tip: NSPoint(x: c.x, y: c.y + (up ? 7 : -7)), width: 15, height: 11, up: up, alpha: 1)
        }
    }

    /// Filled triangle with slightly rounded corners.
    private func triangle(tip: NSPoint, width: CGFloat, height: CGFloat, up: Bool, alpha: CGFloat) {
        let base = tip.y + (up ? -height : height)
        let path = NSBezierPath()
        path.move(to: tip)
        path.line(to: NSPoint(x: tip.x + width / 2, y: base))
        path.line(to: NSPoint(x: tip.x - width / 2, y: base))
        path.close()
        path.lineJoinStyle = .round
        path.lineWidth = 2
        let color = NSColor(white: 0.94, alpha: alpha)
        NSGraphicsContext.saveGraphicsState()
        // One transparency layer, so fill and rounding stroke do not double up.
        let context = NSGraphicsContext.current?.cgContext
        context?.setAlpha(alpha)
        context?.beginTransparencyLayer(auxiliaryInfo: nil)
        color.withAlphaComponent(1).set()
        path.fill()
        path.stroke()
        context?.endTransparencyLayer()
        NSGraphicsContext.restoreGraphicsState()
    }
}
