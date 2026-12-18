import AppKit
import QuartzCore
import TunlukCore

/// Never takes focus, never receives the mouse.
final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The translucent "this is where the window will go" overlay. It is a
/// separate panel ordered directly *below* the dragged window, so the real
/// window is never resized while dragging.
final class PreviewController {
    private var panel: PreviewPanel?
    private var tint: NSView?
    private var visible = false
    private var generation = 0

    private let cornerRadius: CGFloat = 14
    private let inset: CGFloat = 4

    /// Spring-like curve with a slight overshoot. A window frame cannot run a real
    /// spring, and the behind-window blur does not follow a layer transform.
    private var spring: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.25, 1.18, 0.45, 1.0) }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// `frame` is in global top-left coordinates.
    func show(frame: CGRect, below windowID: CGWindowID?) {
        let p = panel ?? makePanel()
        let target = Geometry.flip(frame.insetBy(dx: inset, dy: inset), primaryHeight: DisplayManager.primaryHeight)
        generation += 1   // invalidates any pending hide completion
        applyColors()

        if !visible {
            visible = true
            let fadingOut = p.isVisible && p.alphaValue > 0.01   // re-shown mid fade-out: continue from there
            if !fadingOut {
                let start = reduceMotion ? target : target.insetBy(dx: target.width * 0.02, dy: target.height * 0.02) // 0.96 → 1
                jump(p, frame: start, alpha: 0)
                p.orderFrontRegardless()
                if let windowID { p.order(.below, relativeTo: Int(windowID)) }
            }
            animate(0.18) {
                p.animator().setFrame(target, display: true)
                p.animator().alphaValue = 1
            }
        } else {
            if !p.isVisible {   // safety: something ordered us out behind our back
                jump(p, frame: target, alpha: 1)
                p.orderFrontRegardless()
                if let windowID { p.order(.below, relativeTo: Int(windowID)) }
                return
            }
            if reduceMotion, p.frame != target { jump(p, frame: target, alpha: 0) }   // no sliding, fade only
            animate(0.2) {
                p.animator().setFrame(target, display: true)
                p.animator().alphaValue = 1
            }
        }
    }

    func hide() { hide(immediately: false) }

    func hide(immediately: Bool) {
        generation += 1
        let g = generation
        let wasVisible = visible
        visible = false
        guard let p = panel else { return }
        if immediately || !wasVisible {
            jump(p, frame: p.frame, alpha: 0)
            p.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.09
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == g else { return }   // re-shown meanwhile
            p.orderOut(nil)
        })
        // Safety net: never leave the preview on screen if the completion is lost.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.generation == g, !self.visible else { return }
            p.orderOut(nil)
        }
    }

    /// Sets frame/alpha at once and cancels any animation in flight.
    private func jump(_ p: NSPanel, frame: CGRect, alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0
            ctx.allowsImplicitAnimation = false
            p.animator().setFrame(frame, display: false)
            p.animator().alphaValue = alpha
        }, completionHandler: nil)
        p.setFrame(frame, display: false)
        p.alphaValue = alpha
    }

    private func animate(_ duration: TimeInterval, _ changes: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0.15 : duration
            ctx.timingFunction = reduceMotion ? CAMediaTimingFunction(name: .easeOut) : spring
            ctx.allowsImplicitAnimation = true
            changes()
        }
    }

    private func applyColors() {
        guard let tint, let layer = tint.layer else { return }
        // Resolve dynamic colors for the current light/dark appearance and accent.
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let accent = NSColor.controlAccentColor
            if dark {
                layer.backgroundColor = accent.withAlphaComponent(0.13).cgColor
                layer.borderColor = NSColor.white.withAlphaComponent(0.42).cgColor
            } else {
                layer.backgroundColor = accent.withAlphaComponent(0.08).cgColor
                layer.borderColor = NSColor.white.withAlphaComponent(0.82).cgColor
            }
        }
    }

    private func makePanel() -> PreviewPanel {
        let p = PreviewPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.level = .normal   // same level as normal windows, so relative ordering works
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        container.autoresizesSubviews = true

        // .popover: light, neutral, adaptive blur (white-ish in light mode,
        // soft grey in dark mode) - far less heavy than .hudWindow.
        let fx = NSVisualEffectView(frame: container.bounds)
        fx.autoresizingMask = [.width, .height]
        fx.material = .popover
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.maskImage = Self.roundedMask(radius: cornerRadius)

        let t = NSView(frame: container.bounds)
        t.autoresizingMask = [.width, .height]
        t.wantsLayer = true
        t.layer?.cornerRadius = cornerRadius
        t.layer?.cornerCurve = .continuous
        t.layer?.borderWidth = 1
        t.layer?.masksToBounds = true

        container.addSubview(fx)
        container.addSubview(t)
        p.contentView = container
        panel = p
        tint = t
        return p
    }

#if tunluk_dev
    @MainActor static func renderDebug(to path: String) {
        let controller = PreviewController()
        let panel = controller.makePanel()
        panel.setFrame(NSRect(x: 0, y: 0, width: 480, height: 300), display: false)
        controller.applyColors()
        guard let view = panel.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
#endif

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let img = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        img.resizingMode = .stretch
        return img
    }
}
