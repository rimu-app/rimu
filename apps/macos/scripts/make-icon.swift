// Draws the app icon and writes an .iconset directory.
// Usage: swift make-icon.swift <out.iconset>
// Run by package.sh; `iconutil` turns the result into AppIcon.icns.
//
// The icon is the front of an envelope with a stamp in its corner ("E1 · Blue
// stamp" on the Figma "Icon concepts" page, and the "App icon" component).
import AppKit

/// Side of the tile in design units. All geometry below is measured from the
/// tile's top-left corner, with y pointing down.
let designSide: CGFloat = 104
/// Corner radius of the tile in design units.
let designRadius: CGFloat = 24

/// One drawing of the icon. Small sizes get a simpler drawing with a larger
/// stamp and fewer, larger perforations, so the icon stays readable.
struct Drawing {
    /// Top-left corner of the stamp.
    let stampOrigin: CGPoint
    /// Side of the square stamp.
    let stampSide: CGFloat
    /// Number of perforation bites on each side of the stamp.
    let bites: Int
    /// Nominal radius of one bite.
    let biteRadius: CGFloat
    /// Whether the stamp shows its lighter inner panel.
    let hasInnerPanel: Bool
    /// The address lines on the envelope.
    let lines: [CGRect]
}

let largeDrawing = Drawing(
    stampOrigin: CGPoint(x: 56, y: 10), stampSide: 34, bites: 4, biteRadius: 2.2, hasInnerPanel: true,
    lines: [CGRect(x: 14, y: 66, width: 50, height: 6.5), CGRect(x: 14, y: 81, width: 32, height: 6.5)])
let mediumDrawing = Drawing(
    stampOrigin: CGPoint(x: 50, y: 8), stampSide: 42, bites: 3, biteRadius: 3.4, hasInnerPanel: true,
    lines: [CGRect(x: 12, y: 64, width: 54, height: 10), CGRect(x: 12, y: 81, width: 34, height: 10)])
let smallDrawing = Drawing(
    stampOrigin: CGPoint(x: 40, y: 8), stampSide: 50, bites: 3, biteRadius: 4.6, hasInnerPanel: false,
    lines: [CGRect(x: 10, y: 76, width: 48, height: 13)])

/// Pick the drawing for a bitmap size.
///
/// - Parameter pixels: Side of the bitmap in pixels.
/// - Returns: The small drawing up to 16 px, the medium one up to 32 px, and
///   the large one above that.
func drawing(forPixels pixels: Int) -> Drawing {
    if pixels <= 16 { return smallDrawing }
    if pixels <= 32 { return mediumDrawing }
    return largeDrawing
}

/// An sRGB colour from a hex value such as `0x1F7AA3`.
func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: alpha
    ).cgColor
}

/// Outline of a square stamp with soft perforations: round bites whose teeth
/// and outer corners are rounded too.
///
/// - Parameters:
///   - origin: Top-left corner of the stamp.
///   - side: Side of the stamp.
///   - bites: Number of bites on each side.
///   - radius: Nominal bite radius. The bite itself is drawn a little smaller
///     and the teeth are rounded with about half of it.
/// - Returns: A closed path, flattened into short line segments.
func stampPath(origin: CGPoint, side: CGFloat, bites: Int, radius: CGFloat) -> CGPath {
    let bite = radius * 0.95
    let fillet = radius * 0.55
    // Half-width of one bite including its two fillets.
    let reach = ((bite + fillet) * (bite + fillet) - fillet * fillet).squareRoot()
    // The teeth between bites share what the bites leave of the side. The flat
    // top of the two corner teeth is 2.3 times as wide: a corner tooth flares
    // on one side only and loses its outer edge to the rounding, so it needs
    // that much to look sturdier than the teeth between bites.
    let cornerFactor: CGFloat = 2.3
    let tooth = (side - 2 * CGFloat(bites) * reach) / (CGFloat(bites) - 1 + 2 * cornerFactor)
    let cornerTooth = tooth * cornerFactor
    let corner = max(0.4, min(fillet, cornerTooth * 0.6))
    // Angle at which a fillet meets the bite.
    let join = atan2(reach, fillet)
    let steps = 12

    // One side, as (distance along the side, depth into the stamp).
    var profile: [CGPoint] = [CGPoint(x: corner, y: 0)]
    for index in 0..<bites {
        let center = cornerTooth + reach + CGFloat(index) * (2 * reach + tooth)
        for step in 0...steps {
            let angle = join * CGFloat(step) / CGFloat(steps)
            profile.append(CGPoint(x: center - reach + fillet * sin(angle), y: fillet - fillet * cos(angle)))
        }
        for step in 0...steps {
            let angle = join - 2 * join * CGFloat(step) / CGFloat(steps)
            profile.append(CGPoint(x: center - bite * sin(angle), y: bite * cos(angle)))
        }
        for step in 0...steps {
            let angle = join - join * CGFloat(step) / CGFloat(steps)
            profile.append(CGPoint(x: center + reach - fillet * sin(angle), y: fillet - fillet * cos(angle)))
        }
    }
    profile.append(CGPoint(x: side - corner, y: 0))
    for step in 1...steps {
        let angle = CGFloat.pi / 2 * CGFloat(step) / CGFloat(steps)
        profile.append(CGPoint(x: side - corner + corner * sin(angle), y: corner - corner * cos(angle)))
    }

    let path = CGMutablePath()
    for edge in 0..<4 {
        for (index, point) in profile.enumerated() {
            let along = point.x
            let depth = point.y
            let mapped: CGPoint
            switch edge {
            case 0: mapped = CGPoint(x: origin.x + along, y: origin.y + depth)
            case 1: mapped = CGPoint(x: origin.x + side - depth, y: origin.y + along)
            case 2: mapped = CGPoint(x: origin.x + side - along, y: origin.y + side - depth)
            default: mapped = CGPoint(x: origin.x + depth, y: origin.y + side - along)
            }
            if edge == 0 && index == 0 { path.move(to: mapped) } else { path.addLine(to: mapped) }
        }
    }
    path.closeSubpath()
    return path
}

/// Fill the current clip with a top-to-bottom gradient.
///
/// - Parameters:
///   - ctx: The context to draw into.
///   - top: Colour at `from`.
///   - bottom: Colour at `to`.
///   - from: The y where the gradient starts, in design units.
///   - to: The y where the gradient ends, in design units.
func fillVertically(_ ctx: CGContext, top: CGColor, bottom: CGColor, from: CGFloat, to: CGFloat) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(
        gradient, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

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
    let art = drawing(forPixels: pixels)
    // Flip to the design's top-left origin.
    ctx.translateBy(x: inset, y: side - inset)
    ctx.scaleBy(x: scale, y: -scale)

    // The envelope: a white tile with a soft shadow and a hairline edge.
    let tileRect = CGRect(x: 0, y: 0, width: designSide, height: designSide)
    let tile = CGPath(roundedRect: tileRect, cornerWidth: designRadius, cornerHeight: designRadius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.012), blur: side * 0.03, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(tile)
    ctx.setFillColor(color(0xF1F4F7))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    fillVertically(ctx, top: color(0xFFFFFF), bottom: color(0xE3EAF0), from: 0, to: designSide)
    ctx.restoreGState()

    ctx.addPath(
        CGPath(
            roundedRect: tileRect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: designRadius - 0.5,
            cornerHeight: designRadius - 0.5, transform: nil))
    ctx.setStrokeColor(color(0xD3DDE6))
    ctx.setLineWidth(1)
    ctx.strokePath()

    // The address lines.
    ctx.setFillColor(color(0xCFD9E2))
    for line in art.lines {
        ctx.addPath(CGPath(roundedRect: line, cornerWidth: line.height / 2, cornerHeight: line.height / 2, transform: nil))
        ctx.fillPath()
    }

    // The stamp.
    ctx.saveGState()
    ctx.addPath(stampPath(origin: art.stampOrigin, side: art.stampSide, bites: art.bites, radius: art.biteRadius))
    ctx.clip()
    fillVertically(ctx, top: color(0x4FB0DE), bottom: color(0x1F7AA3), from: art.stampOrigin.y, to: art.stampOrigin.y + art.stampSide)
    ctx.restoreGState()
    if art.hasInnerPanel {
        let panel = CGRect(
            x: art.stampOrigin.x + art.stampSide * 0.2, y: art.stampOrigin.y + art.stampSide * 0.2,
            width: art.stampSide * 0.6, height: art.stampSide * 0.6)
        ctx.addPath(CGPath(roundedRect: panel, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.setFillColor(color(0xFFFFFF, alpha: 0.26))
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
