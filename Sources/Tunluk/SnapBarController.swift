import AppKit
import QuartzCore
import TunlukCore

/// Draws the layout panel: one tile per layout, cells highlighted on hover.
/// Purely visual — hit testing is done by DragController from the cursor
/// position, because during a drag the mouse belongs to the dragged window.
final class SnapBarView: NSView {
    var highlighted: (layout: Int, cell: Int)? {
        didSet {
            // Cross-fade the redraw so the highlight moves softly between cells.
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.15
            layer?.add(fade, forKey: "highlight")
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }   // top-left, same as SnapBar geometry

    override func draw(_ dirtyRect: NSRect) {
        let bar = bounds   // the panel may be narrower than SnapBar.size on small screens (tiles scale)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let tileFill = dark ? NSColor.white.withAlphaComponent(0.09) : NSColor.white.withAlphaComponent(0.42)
        let cellFill = dark ? NSColor.white.withAlphaComponent(0.20) : NSColor.black.withAlphaComponent(0.12)
        let barBorder = dark ? NSColor.white.withAlphaComponent(0.32) : NSColor.white.withAlphaComponent(0.78)
        let accent = NSColor.controlAccentColor
        let onBorder = NSColor.white.withAlphaComponent(dark ? 0.72 : 0.9)

        // Bar outline (glass edge).
        barBorder.setStroke()
        let outline = NSBezierPath(roundedRect: bar.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        outline.lineWidth = 1
        outline.stroke()

        for i in SnapBar.layouts.indices {
            let tile = SnapBar.tileFrame(i, in: bar)
            tileFill.setFill()
            NSBezierPath(roundedRect: tile, xRadius: 9, yRadius: 9).fill()
            barBorder.withAlphaComponent(dark ? 0.25 : 0.48).setStroke()
            let tileEdge = NSBezierPath(roundedRect: tile.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.5, yRadius: 8.5)
            tileEdge.lineWidth = 1
            tileEdge.stroke()
            for j in SnapBar.layouts[i].indices {
                let isOn = highlighted?.layout == i && highlighted?.cell == j
                // Draw within the exact hit frame. Its inset leaves a visible seam between segments.
                let hit = SnapBar.cellFrame(layout: i, cell: j, in: bar)
                let r = hit.insetBy(dx: isOn ? 0.5 : 1, dy: isOn ? 0.5 : 1)
                if isOn {
                    NSGraphicsContext.saveGraphicsState()
                    let shadow = NSShadow()
                    shadow.shadowColor = accent.withAlphaComponent(0.42)
                    shadow.shadowBlurRadius = 7
                    shadow.set()
                }
                (isOn ? accent : cellFill).setFill()
                NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
                if isOn { NSGraphicsContext.restoreGraphicsState() }
                if isOn {
                    onBorder.setStroke()
                    let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5)
                    path.lineWidth = 1
                    path.stroke()
                }
            }
        }
    }
}

final class SnapBarController {
    private var panel: PreviewPanel?
    private var barView: SnapBarView?
    private(set) var isVisible = false
    private var generation = 0

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// `frame` in global top-left coordinates (from `SnapBar.frame(on:)`).
    func show(frame: CGRect) {
        let p = panel ?? makePanel()
        let cocoa = Geometry.flip(frame, primaryHeight: DisplayManager.primaryHeight)
        generation += 1   // invalidates any pending hide completion

        if isVisible && p.isVisible {
            if p.frame != cocoa { p.setFrame(cocoa, display: true) }   // don't disturb a running entrance
            return
        }
        isVisible = true
        barView?.highlighted = nil
        barView?.needsDisplay = true   // re-resolve colors for current appearance/accent

        let rm = reduceMotion
        let start = rm ? cocoa : cocoa.offsetBy(dx: 0, dy: 14)   // above, slides down into place
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0
            ctx.allowsImplicitAnimation = false
            p.animator().setFrame(start, display: false)
            p.animator().alphaValue = 0
        }, completionHandler: nil)
        p.setFrame(start, display: false)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = rm ? 0.15 : 0.22
            ctx.timingFunction = rm ? CAMediaTimingFunction(name: .easeOut)
                                    : CAMediaTimingFunction(controlPoints: 0.25, 1.18, 0.45, 1.0)
            ctx.allowsImplicitAnimation = true
            p.animator().setFrame(cocoa, display: true)
            p.animator().alphaValue = 1
        }
    }

    func highlight(_ cell: (layout: Int, cell: Int)?) {
        guard let v = barView else { return }
        if v.highlighted?.layout != cell?.layout || v.highlighted?.cell != cell?.cell { v.highlighted = cell }
    }

    func hide() { hide(immediately: false) }

    func hide(immediately: Bool) {
        generation += 1
        let g = generation
        let wasVisible = isVisible
        isVisible = false
        guard let p = panel else { return }
        if immediately || !wasVisible {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0
                ctx.allowsImplicitAnimation = false
                p.animator().alphaValue = 0
            }, completionHandler: nil)
            p.alphaValue = 0
            p.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.09
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == g else { return }
            p.orderOut(nil)
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.generation == g, !self.isVisible else { return }
            p.orderOut(nil)
        }
    }

    private func makePanel() -> PreviewPanel {
        let size = SnapBar.size
        let p = PreviewPanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.level = .floating   // above the window being dragged
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        let fx = NSVisualEffectView(frame: container.bounds)
        fx.autoresizingMask = [.width, .height]
        fx.material = .popover   // same glass as the preview
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 14
        fx.layer?.cornerCurve = .continuous
        fx.layer?.masksToBounds = true

        let v = SnapBarView(frame: container.bounds)
        v.wantsLayer = true
        v.autoresizingMask = [.width, .height]
        container.addSubview(fx)
        container.addSubview(v)
        p.contentView = container
        panel = p
        barView = v
        return p
    }

#if tunluk_dev
    @MainActor static func renderDebug(to path: String) {
        let controller = SnapBarController()
        let panel = controller.makePanel()
        controller.barView?.highlighted = (layout: 4, cell: 1)
        guard let view = panel.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
#endif
}
