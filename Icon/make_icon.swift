// Draws Icon/AppIcon.icns. Run from the project folder: swift Icon/make_icon.swift
import AppKit

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func draw(_ pixels: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    // Standard macOS tile: 824 pt centred in 1024.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(pixels) / 1024), blur: 24 * CGFloat(pixels) / 1024, color: color(0, 0.3))
    c.addPath(tile); c.setFillColor(color(0x1B1F4B)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(tile); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(0x4A4FD8), color(0x1B1F4B)] as CFArray, locations: [0, 1])!,
                         start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    c.restoreGState()

    // Voice: rounded bars. Fewer, thicker ones at small sizes so they stay readable.
    let small = pixels <= 64
    let heights: [CGFloat] = small ? [170, 400, 240] : [110, 230, 390, 270, 150]
    let width: CGFloat = small ? 78 : 50, step: CGFloat = small ? 140 : 90
    let left: CGFloat = 232
    c.setFillColor(color(0xFFFFFF))
    for (i, h) in heights.enumerated() {
        let r = CGRect(x: left + CGFloat(i) * step, y: 512 - h / 2, width: width, height: h)
        c.addPath(CGPath(roundedRect: r, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil))
    }
    c.fillPath()

    // Text: an insertion cursor.
    let x: CGFloat = small ? 725 : 738, top: CGFloat = 742, bottom: CGFloat = 282, arm: CGFloat = 62
    c.setStrokeColor(color(0x5CF2D0))
    c.setLineWidth(small ? 66 : 40); c.setLineCap(.round); c.setLineJoin(.round)
    c.move(to: CGPoint(x: x, y: bottom + 30)); c.addLine(to: CGPoint(x: x, y: top - 30))
    for (end, inner) in [(top, top - 46), (bottom, bottom + 46)] {
        c.move(to: CGPoint(x: x - arm, y: end))
        c.addQuadCurve(to: CGPoint(x: x, y: inner), control: CGPoint(x: x - 6, y: end))
        c.addQuadCurve(to: CGPoint(x: x + arm, y: end), control: CGPoint(x: x + 6, y: end))
    }
    c.strokePath()
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("Murmur-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
// No 16 and 32 pixel versions: macOS puts those on a grey plate, but scales the larger ones down cleanly.
for size in [32, 128, 256, 512] {
    if size > 32 { try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png")) }
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", "Icon/AppIcon.icns"]
try tool.run()
tool.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
