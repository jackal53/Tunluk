// Builds Resources/AppIcon.icns from the approved artwork Resources/icon/tunluk-icon.png.
// The artwork itself is untouched: only the outer transparent margin is normalised, then
// every size is resampled from that master. macOS 26+ puts icons with a large transparent
// margin on a grey plate, so the artwork is made (almost) full-bleed: 1000/1024.
// Usage: swift scripts/make_app_icon_from_png.swift
import AppKit
import CoreImage

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = root.appendingPathComponent("Resources/icon/tunluk-icon.png")
guard let rep = NSBitmapImageRep(data: try Data(contentsOf: source)), let cg = rep.cgImage else {
    fatalError("cannot read \(source.path)")
}

// Bounding box of visible (alpha > 0) pixels.
var minX = cg.width, minY = cg.height, maxX = 0, maxY = 0
for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide {
    if (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.004 {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
    }
}}
let crop = cg.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))!

func render(_ px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    // macOS 26+ masks full-bleed artwork itself; a smaller symbol gets put on a grey plate.
    let fill = Double(ProcessInfo.processInfo.environment["ICON_FILL"] ?? "1000") ?? 1000
    let side = Double(px) * fill / 1024.0
    let scale = side / Double(max(crop.width, crop.height))
    let w = Double(crop.width) * scale, h = Double(crop.height) * scale
    ctx.draw(crop, in: CGRect(x: (Double(px) - w) / 2, y: (Double(px) - h) / 2, width: w, height: h))
    // Black outline over the artwork's outer silver rim: paint the band between the
    // silhouette and its eroded copy black, so the icon edge reads as a dark stroke.
    let stroke = Double(ProcessInfo.processInfo.environment["ICON_STROKE"] ?? "0.022") ?? 0.022
    if stroke > 0 {
        let base = CIImage(cgImage: ctx.makeImage()!)
        let mask = base.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        let eroded = mask.applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": max(1, side * stroke)])
            .cropped(to: base.extent)
        let band = mask.applyingFilter("CIDifferenceBlendMode", parameters: ["inputBackgroundImage": eroded])
            .applyingFilter("CIMaskToAlpha")
        let black = CIImage(color: CIColor(red: 0.02, green: 0.02, blue: 0.02)).cropped(to: base.extent)
        let ci = CIContext()
        if let edge = ci.createCGImage(black.applyingFilter("CIBlendWithAlphaMask", parameters: [
            "inputBackgroundImage": CIImage.empty(), "inputMaskImage": band]), from: base.extent) {
            ctx.setBlendMode(.sourceAtop); ctx.draw(edge, in: base.extent)
        }
    }
    let out = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return out.representation(using: .png, properties: [:])!
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(getpid()).iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try p.run(); p.waitUntilExit()
guard p.terminationStatus == 0 else { fatalError("iconutil failed") }
print("AppIcon.icns written; iconset kept at \(iconset.path)")
