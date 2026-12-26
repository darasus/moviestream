import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments[1]

let repo = URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let mark = NSImage(contentsOf: repo.appendingPathComponent("assets/mark.svg"))!
let background = NSImage(contentsOf: repo.appendingPathComponent("scripts/icon-background.svg"))!

enum Layer { case back, front, shelf, mark }

/// Center the wordmark as a unit on both Top Shelf aspect ratios.
func drawWordmark(width: CGFloat, height: CGFloat) {
    let size = height * 0.30
    let label = NSAttributedString(string: "MovieStream", attributes: [
        .font: NSFont.systemFont(ofSize: size * 0.64, weight: .bold),
        .foregroundColor: NSColor.white,
        .kern: -size * 0.012,
    ])
    let gap = size * 0.1
    let x = (width - label.size().width - size - gap) / 2
    mark.draw(in: CGRect(x: x, y: (height - size) / 2, width: size, height: size))
    label.draw(at: CGPoint(x: x + size + gap, y: (height - label.size().height) / 2))
}

func render(_ w: Int, _ h: Int, _ layer: Layer, _ path: String) {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let W = CGFloat(w), H = CGFloat(h)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let bounds = CGRect(x: 0, y: 0, width: W, height: H)
    switch layer {
    case .back:
        // Keep the tvOS parallax layers separate and match the light Apple icon.
        let pearl = NSGradient(starting: .white, ending: NSColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1))!
        pearl.draw(in: bounds, angle: -90)
    case .front:
        let side = H * 0.76
        // The wider left edge of the play symbol puts its visual center left of its bounds.
        mark.draw(in: CGRect(x: W / 2 - side * 0.44, y: (H - side) / 2, width: side, height: side))
    case .shelf:
        background.draw(in: bounds)
        drawWordmark(width: W, height: H)
    case .mark:
        mark.draw(in: bounds)
    }
    NSGraphicsContext.restoreGraphicsState()

    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest), "Could not write \(path)")
}

let info = #""info" : { "author" : "xcode", "version" : 1 }"#
func write(_ path: String, _ json: String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! json.write(to: url, atomically: true, encoding: .utf8)
}

let cat = "\(out)/Assets.xcassets"
write("\(cat)/Contents.json", "{ \(info) }")
let logo = "\(cat)/MovieStreamMark.imageset"
render(192, 192, .mark, "\(logo)/mark.png")
write("\(logo)/Contents.json", """
{ "images" : [ { "filename" : "mark.png", "idiom" : "tv", "scale" : "1x" } ], \(info) }
""")

let brand = "\(cat)/App Icon & Top Shelf Image.brandassets"
write("\(brand)/Contents.json", """
{ "assets" : [
  { "filename" : "App Icon - App Store.imagestack", "idiom" : "tv", "role" : "primary-app-icon", "size" : "1280x768" },
  { "filename" : "App Icon.imagestack", "idiom" : "tv", "role" : "primary-app-icon", "size" : "400x240" },
  { "filename" : "Top Shelf Image Wide.imageset", "idiom" : "tv", "role" : "top-shelf-image-wide", "size" : "2320x720" },
  { "filename" : "Top Shelf Image.imageset", "idiom" : "tv", "role" : "top-shelf-image", "size" : "1920x720" }
], \(info) }
""")

func stack(_ name: String, _ w: Int, _ h: Int, scales: [Int]) {
    let dir = "\(brand)/\(name).imagestack"
    write("\(dir)/Contents.json", """
    { "layers" : [ { "filename" : "Front.imagestacklayer" }, { "filename" : "Back.imagestacklayer" } ], \(info) }
    """)
    for (layerName, layer) in [("Front", Layer.front), ("Back", Layer.back)] {
        let ldir = "\(dir)/\(layerName).imagestacklayer"
        write("\(ldir)/Contents.json", "{ \(info) }")
        var images: [String] = []
        for s in scales {
            let file = "\(layerName.lowercased())\(s > 1 ? "@\(s)x" : "").png"
            render(w * s, h * s, layer, "\(ldir)/Content.imageset/\(file)")
            images.append(#"{ "filename" : "\#(file)", "idiom" : "tv", "scale" : "\#(s)x" }"#)
        }
        write("\(ldir)/Content.imageset/Contents.json", "{ \"images\" : [ \(images.joined(separator: ", ")) ], \(info) }")
    }
}
stack("App Icon", 400, 240, scales: [1, 2])
stack("App Icon - App Store", 1280, 768, scales: [1])

for (name, w, h) in [("Top Shelf Image", 1920, 720), ("Top Shelf Image Wide", 2320, 720)] {
    let dir = "\(brand)/\(name).imageset"
    var images: [String] = []
    for s in [1, 2] {
        let file = "shelf\(s > 1 ? "@\(s)x" : "").png"
        render(w * s, h * s, .shelf, "\(dir)/\(file)")
        images.append(#"{ "filename" : "\#(file)", "idiom" : "tv", "scale" : "\#(s)x" }"#)
    }
    write("\(dir)/Contents.json", "{ \"images\" : [ \(images.joined(separator: ", ")) ], \(info) }")
}
print("icons written")
