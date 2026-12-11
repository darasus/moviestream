// Usage: swift desktop/icon/make-icon.swift
import AppKit

let here = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let repo = here.deletingLastPathComponent().deletingLastPathComponent()
let mark = NSImage(contentsOf: repo.appendingPathComponent("server/web/mark.svg"))!
let background = NSImage(contentsOf: repo.appendingPathComponent("scripts/icon-background.svg"))!

/// The icon at `px` pixels square, drawn on Apple's 1024 grid and scaled.
func icon(_ px: Int, fullBleed: Bool = false) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    if fullBleed {
        // Draw edge to edge before transforming to the Mac grid. The Home Screen
        // clips touch icons to its own mask.
        background.draw(in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
        ctx.scaleBy(x: 1024 / 824, y: 1024 / 824)
        ctx.translateBy(x: -100, y: -100)
    }

    // A continuous curve around the tile, on the standard 824-point macOS grid.
    let tile = NSBezierPath()
    tile.move(to: NSPoint(x: 646, y: 924))
    for _ in 0..<4 {
        tile.curve(to: NSPoint(x: 924, y: 646),
                   controlPoint1: NSPoint(x: 861, y: 924), controlPoint2: NSPoint(x: 924, y: 861))
        tile.line(to: NSPoint(x: 924, y: 378))
        var rotation = AffineTransform(translationByX: 512, byY: 512)
        rotation.rotate(byDegrees: 90)
        rotation.translate(x: -512, y: -512)
        tile.transform(using: rotation)
    }
    tile.close()

    if !fullBleed {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 20,
                      color: NSColor.black.withAlphaComponent(0.35).cgColor)
        NSColor.black.setFill()
        tile.fill()
        ctx.restoreGState()

        tile.addClip()
        background.draw(in: tile.bounds)
        // An inset, tapered reflection on the glass rim.
        ctx.saveGState()
        ctx.addPath(tile.cgPath)
        ctx.setLineWidth(12)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        let colors = [0.7, 0.07, 0.24].map { NSColor.white.withAlphaComponent($0) }
        NSGradient(colors: colors)!.draw(in: tile.bounds, angle: -72)
        ctx.restoreGState()
    }

    // Optically center the triangle and enlarge it slightly at Finder list sizes.
    let size: CGFloat = px <= 32 ? 680 : 620
    let frame = CGRect(x: 545 - size / 2, y: 512 - size / 2, width: size, height: size)
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 22,
                  color: NSColor.black.withAlphaComponent(0.5).cgColor)
    mark.draw(in: frame)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try icon(180, fullBleed: true).write(to: repo.appendingPathComponent("server/web/touch-icon.png"))

let set = FileManager.default.temporaryDirectory
    .appendingPathComponent("MovieStream-\(getpid()).iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try! icon(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try! icon(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let out = here.appendingPathComponent("MovieStream.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", set.path, "-o", out.path]
try! iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: set)
guard iconutil.terminationStatus == 0 else { exit(1) }
print("Wrote \(out.path)")
