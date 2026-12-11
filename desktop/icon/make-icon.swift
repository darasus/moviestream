// Draws the Mac app's icon, the same play-on-a-screen mark and purple gradient as the Apple
// TV app's, and writes MovieStream.icns next to this file.
// Usage: swift desktop/icon/make-icon.swift
import AppKit

let here = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
}

/// The icon at `px` pixels square, drawn on Apple's 1024 grid and scaled.
func icon(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // The tile: Apple's 824-point rounded square, with a soft shadow under it.
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                            xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowBlurRadius = 20
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.set()
    color(51, 31, 115).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    // Top left to bottom right, the TV icon's colors.
    NSGradient(starting: color(51, 31, 115), ending: color(140, 38, 114))!
        .draw(in: tile, angle: -45)

    // The screen: a rounded outline in the TV icon's proportions.
    let w: CGFloat = 600, h: CGFloat = 384, line: CGFloat = 40
    let screen = NSBezierPath(
        roundedRect: NSRect(x: 512 - w / 2, y: 512 - h / 2, width: w, height: h)
            .insetBy(dx: line / 2, dy: line / 2),
        xRadius: 62, yRadius: 62)
    screen.lineWidth = line
    NSColor.white.withAlphaComponent(0.96).setStroke()
    screen.stroke()

    // The play button, nudged right so it looks centered.
    let t: CGFloat = 170
    let play = NSBezierPath()
    play.move(to: NSPoint(x: 512 - t * 0.42, y: 512 + t / 2))
    play.line(to: NSPoint(x: 512 + t * 0.58, y: 512))
    play.line(to: NSPoint(x: 512 - t * 0.42, y: 512 - t / 2))
    play.close()
    NSColor.white.setFill()
    play.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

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
