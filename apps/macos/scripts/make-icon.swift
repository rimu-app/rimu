// Draws the Shide app icon from the Figma "App icon" component geometry and
// writes an .iconset directory. Usage: swift make-icon.swift <out.iconset>
// Run by package.sh; `iconutil` turns the result into AppIcon.icns.
import AppKit

/// Side of the Figma component the geometry below is measured in.
let designSide: CGFloat = 48
/// Corner radius of the tile in the Figma component.
let designRadius: CGFloat = 11
/// Offset of the "Strip" frame inside the component.
let stripOrigin = CGPoint(x: 5.28, y: 5.78)
/// The three folds of the strip: offset inside the strip, polygon points, colour.
let folds: [(CGPoint, [CGPoint], NSColor)] = [
    (CGPoint(x: 8.58, y: 4.68), [CGPoint(x: 10.14, y: 0), CGPoint(x: 19.5, y: 0), CGPoint(x: 9.36, y: 10.14), CGPoint(x: 0, y: 10.14)], .white),
    (CGPoint(x: 8.58, y: 14.82), [CGPoint(x: 0, y: 0), CGPoint(x: 9.36, y: 0), CGPoint(x: 20.28, y: 8.58), CGPoint(x: 10.92, y: 8.58)],
     NSColor(srgbRed: 0x9E / 255, green: 0xCC / 255, blue: 0xE3 / 255, alpha: 1)),
    (CGPoint(x: 9.36, y: 23.40), [CGPoint(x: 10.14, y: 0), CGPoint(x: 19.5, y: 0), CGPoint(x: 9.36, y: 10.14), CGPoint(x: 0, y: 10.14)], .white),
]

/// Render the icon into a square bitmap.
///
/// - Parameter pixels: Side of the bitmap in pixels.
/// - Returns: PNG data. The tile fills 824/1024 of the canvas, as Apple's
///   macOS icon grid prescribes, with a soft shadow below it.
func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let side = CGFloat(pixels)
    let tileSide = side * 824 / 1024
    let inset = (side - tileSide) / 2
    let scale = tileSide / designSide
    // Flip to the design's top-left origin.
    ctx.translateBy(x: inset, y: side - inset)
    ctx.scaleBy(x: scale, y: -scale)

    let tile = CGPath(
        roundedRect: CGRect(x: 0, y: 0, width: designSide, height: designSide), cornerWidth: designRadius,
        cornerHeight: designRadius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.012), blur: side * 0.03, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(tile)
    ctx.setFillColor(NSColor(srgbRed: 0x1F / 255, green: 0x7A / 255, blue: 0xA3 / 255, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let colors = [
        NSColor(srgbRed: 0x29 / 255, green: 0x8F / 255, blue: 0xBD / 255, alpha: 1).cgColor,
        NSColor(srgbRed: 0x0F / 255, green: 0x33 / 255, blue: 0x54 / 255, alpha: 1).cgColor,
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])!
    // The Figma gradient runs from the upper left to the lower right at about 60 degrees.
    ctx.drawLinearGradient(
        gradient, start: CGPoint(x: designSide * 0.2, y: 0), end: CGPoint(x: designSide * 0.8, y: designSide),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.006), blur: side * 0.015, color: NSColor.black.withAlphaComponent(0.25).cgColor)
    for (origin, points, color) in folds {
        ctx.beginPath()
        for (index, point) in points.enumerated() {
            let p = CGPoint(x: stripOrigin.x + origin.x + point.x, y: stripOrigin.y + origin.y + point.y)
            if index == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
        }
        ctx.closePath()
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
    try! render(pixels: points * scale).write(to: out.appendingPathComponent(name))
}
