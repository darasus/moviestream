// Run from the repository root on macOS with swift scripts/make-icons.swift.
import AppKit
import ImageIO
import UniformTypeIdentifiers

let mark = NSImage(contentsOfFile: "assets/mark.svg")!
let background = NSImage(contentsOfFile: "scripts/icon-background.svg")!
let android = "android/app/src/main/res"

func png(_ width: Int, _ height: Int, alpha: Bool = false,
         draw: (CGRect, CGContext) -> Void) -> Data {
    let format: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: format.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    draw(CGRect(x: 0, y: 0, width: width, height: height), context)
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

func save(_ data: Data, _ path: String) throws {
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
}

// The triangle's visual center sits to the left of its bounding box.
func symbol(in rect: CGRect, scale: CGFloat) {
    let side = rect.height * scale
    mark.draw(in: CGRect(x: rect.midX - side * 0.44, y: rect.midY - side / 2, width: side, height: side))
}

func tile(_ size: Int) -> Data {
    png(size, size) { bounds, context in
        background.draw(in: bounds)
        context.setShadow(offset: CGSize(width: 0, height: -bounds.height * 0.015),
                          blur: bounds.height * 0.032, color: NSColor.black.withAlphaComponent(0.44).cgColor)
        symbol(in: bounds, scale: 0.76)
    }
}

// Icon Composer supplies the system background and appearance variants.
try save(Data(contentsOf: URL(fileURLWithPath: "assets/mark.svg")), "apple/AppIcon.icon/Assets/Ribbons.svg")

// Compose uses a small square tile independently of the adaptive launcher icon.
try save(tile(180), "\(android)/drawable-nodpi/mark.png")

// 108 dp at xxxhdpi. Leave the outside 18 dp clear of the foreground mark.
// Its alpha also supplies the silhouette for wallpaper-themed icons.
try save(png(432, 432) { bounds, _ in background.draw(in: bounds) },
         "\(android)/drawable-xxxhdpi/launcher_background.png")
try save(png(432, 432, alpha: true) { bounds, _ in symbol(in: bounds, scale: 56.0 / 108) },
         "\(android)/drawable-xxxhdpi/launcher_foreground.png")

let banner = png(320, 180) { bounds, context in
    NSColor.black.setFill()
    bounds.fill()
    NSImage(contentsOfFile: "assets/horizon.jpg")!.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 0.62)
    let label = NSAttributedString(string: "MovieStream", attributes: [
        .font: NSFont.systemFont(ofSize: 29, weight: .bold), .kern: -0.5, .foregroundColor: NSColor.white
    ])
    let left = (bounds.width - label.size().width - 58) / 2 - 6
    context.setShadow(offset: .init(width: 0, height: -2), blur: 6, color: NSColor.black.cgColor)
    mark.draw(in: CGRect(x: left, y: 63, width: 54, height: 54))
    label.draw(at: CGPoint(x: left + 58, y: bounds.midY - label.size().height / 2))
}
try save(banner, "\(android)/drawable-nodpi/banner.png")

// Windows uses the free-standing mark. Render every size from the vector so
// Explorer and the taskbar need not downsample a single large icon.
let sizes = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
var directory = Data([0, 0, 1, 0, UInt8(sizes.count), 0])
var payload = Data()
for size in sizes {
    let frame = png(size, size, alpha: true) { bounds, _ in
        mark.draw(in: bounds)
    }
    // ICONDIR + one 16-byte ICONDIRENTRY per PNG. 0 denotes a 256px edge.
    let edge = UInt8(size == 256 ? 0 : size)
    directory.append(contentsOf: [edge, edge, 0, 0, 1, 0, 32, 0])
    for value in [frame.count, 6 + 16 * sizes.count + payload.count] {
        withUnsafeBytes(of: UInt32(value).littleEndian) { directory.append(contentsOf: $0) }
    }
    payload.append(frame)
}
try save(directory + payload, "windows/MovieStream.ico")
