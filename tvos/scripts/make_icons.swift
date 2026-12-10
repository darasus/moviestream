import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments[1]

enum Layer { case back, front, shelf }

func render(_ w: Int, _ h: Int, _ layer: Layer, _ path: String) {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let W = CGFloat(w), H = CGFloat(h)
    if layer != .front {
        let colors = [CGColor(srgbRed: 0.20, green: 0.12, blue: 0.45, alpha: 1),
                      CGColor(srgbRed: 0.55, green: 0.15, blue: 0.45, alpha: 1)] as CFArray
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])
    }
    if layer != .back {
        // A screen with a play button.
        let s = min(W, H) * (layer == .shelf ? 0.5 : 0.62)
        let cx = layer == .shelf ? W * 0.5 : W / 2, cy = H / 2
        let screen = CGRect(x: cx - s * 0.8, y: cy - s * 0.5, width: s * 1.6, height: s)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
        ctx.setLineWidth(s * 0.07)
        ctx.addPath(CGPath(roundedRect: screen, cornerWidth: s * 0.14, cornerHeight: s * 0.14, transform: nil))
        ctx.strokePath()
        let t = s * 0.42
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.move(to: CGPoint(x: cx - t * 0.38, y: cy - t * 0.5))
        ctx.addLine(to: CGPoint(x: cx - t * 0.38, y: cy + t * 0.5))
        ctx.addLine(to: CGPoint(x: cx + t * 0.5, y: cy))
        ctx.closePath()
        ctx.fillPath()
    }
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}

let info = #""info" : { "author" : "xcode", "version" : 1 }"#
func write(_ path: String, _ json: String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! json.write(to: url, atomically: true, encoding: .utf8)
}

let cat = "\(out)/Assets.xcassets"
write("\(cat)/Contents.json", "{ \(info) }")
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
