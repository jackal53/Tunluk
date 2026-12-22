#!/usr/bin/env swift
// Draws the DMG window background (brand dark blueprint design; light pills keep Finder's dark labels legible).
// Geometry must match scripts/make_dmg.sh: 660x400 pt content, icons centred at (180,190) and (480,190).
import AppKit
import CoreText
import CoreGraphics
import Foundation

func registeredFont(_ file: String, size: CGFloat) throws -> NSFont {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/fonts/\(file).ttf")
    guard CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil),
          let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
          let descriptor = descriptors.first else { throw CocoaError(.fileReadCorruptFile) }
    return CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
}

let titleFont = NSFont.systemFont(ofSize: 22, weight: .semibold)
let hintFont = NSFont.systemFont(ofSize: 13, weight: .medium)

let width = 660
let height = 436   // 400 pt layout + room for a Finder tab bar
let leftIcon = CGPoint(x: 180, y: 190)    // Finder coordinates (origin top-left)
let rightIcon = CGPoint(x: 480, y: 190)
let output = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Resources/dmg", isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, a])!
}
/// Finder y (top-left origin) -> CoreGraphics y (bottom-left origin).
func flip(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: CGFloat(height) - p.y) }

func render(scale: Int, name: String) throws {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bitmapFormat: [], bytesPerRow: 0, bitsPerPixel: 0
    ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "tunluk_dmg", code: 1)
    }
    bitmap.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let ctx = graphics.cgContext
    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    let space = CGColorSpaceCreateDeviceRGB()

    // Brand dark base (#080808 family) with a faint silver light from above.
    let base = CGGradient(colorsSpace: space, colors: [color(0.085, 0.085, 0.09), color(0.031, 0.031, 0.031)] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(base, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: 0, y: 0), options: [])
    let top = flip(CGPoint(x: CGFloat(width) / 2, y: 0))
    let sheen = CGGradient(colorsSpace: space, colors: [color(0.77, 0.77, 0.77, 0.10), color(0.77, 0.77, 0.77, 0)] as CFArray,
                           locations: [0, 1])!
    ctx.drawRadialGradient(sheen, startCenter: top, startRadius: 0, endCenter: top, endRadius: 360, options: [])

    // Blueprint look (as in the intro): hairline outline + corner ticks around each icon, and a
    // small light-silver pill behind Finder's label (Finder draws labels dark on picture backgrounds).
    for center in [leftIcon, rightIcon] {
        let rect = CGRect(x: center.x - 86, y: CGFloat(height) - (center.y + 70), width: 172, height: 152)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 28, cornerHeight: 28, transform: nil))
        ctx.setStrokeColor(color(0.77, 0.77, 0.77, 0.22)); ctx.setLineWidth(1); ctx.strokePath()
        ctx.setStrokeColor(color(0.77, 0.77, 0.77, 0.55)); ctx.setLineWidth(1)
        let t: CGFloat = 9, o = rect.insetBy(dx: -8, dy: -8)
        for (x, y, dx, dy) in [(o.minX, o.minY, 1.0, 1.0), (o.maxX, o.minY, -1.0, 1.0), (o.minX, o.maxY, 1.0, -1.0), (o.maxX, o.maxY, -1.0, -1.0)] {
            ctx.move(to: CGPoint(x: x + dx * t, y: y)); ctx.addLine(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x, y: y + dy * t))
        }
        ctx.strokePath()
        let labelY = CGFloat(height) - (center.y + 83)
        let pill = CGRect(x: center.x - 52, y: labelY - 11, width: 104, height: 22)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 11, cornerHeight: 11, transform: nil))
        ctx.setFillColor(color(0.80, 0.80, 0.81)); ctx.fillPath()
    }

    // Silver dashed arrow between the plates.
    let y = CGFloat(height) - leftIcon.y
    let x0 = leftIcon.x + 104, x1 = rightIcon.x - 104
    ctx.setStrokeColor(color(0.77, 0.77, 0.77, 0.9))
    ctx.setLineWidth(2.5)
    ctx.setLineCap(.round)
    ctx.setLineDash(phase: 0, lengths: [2, 7])
    ctx.move(to: CGPoint(x: x0, y: y)); ctx.addLine(to: CGPoint(x: x1 - 6, y: y)); ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: x1 - 11, y: y + 8)); ctx.addLine(to: CGPoint(x: x1, y: y))
    ctx.addLine(to: CGPoint(x: x1 - 11, y: y - 8)); ctx.strokePath()

    func centered(_ text: String, font: NSFont, color c: NSColor, finderY: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font,
                                                     .foregroundColor: c]
        let s = NSAttributedString(string: text, attributes: attrs)
        let sz = s.size()
        s.draw(at: NSPoint(x: (CGFloat(width) - sz.width) / 2, y: CGFloat(height) - finderY - sz.height / 2))
    }
    centered("Tunluk", font: titleFont, color: NSColor(white: 0.97, alpha: 1), finderY: 52)
    centered("Drag Tunluk to Applications to install", font: hintFont,
             color: NSColor(white: 0.77, alpha: 1), finderY: 345)

    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "tunluk_dmg", code: 2)
    }
    try png.write(to: output.appendingPathComponent(name))
}

try render(scale: 1, name: "background.png")
try render(scale: 2, name: "background@2x.png")
let tiff = Process()
tiff.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
tiff.arguments = ["-cathidpicheck", output.appendingPathComponent("background.png").path,
                  output.appendingPathComponent("background@2x.png").path,
                  "-out", output.appendingPathComponent("background.tiff").path]
try tiff.run(); tiff.waitUntilExit()
guard tiff.terminationStatus == 0 else { throw NSError(domain: "tunluk_dmg", code: 3) }
print("OK: Resources/dmg/background.png, background@2x.png and background.tiff")
