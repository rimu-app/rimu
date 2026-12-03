import AppKit
import KitteCore

/// Turns a cached logo's bytes into an image with `NSImage` only (no web
/// view, so an SVG's scripts never run).
enum LogoDecoder {
    /// Decode a logo. An icon file with several sizes keeps only its largest
    /// representation, so the 18 pt drawing never upscales a small one when a
    /// larger exists. Small images (a 16 px favicon) are kept: the frame draws
    /// every logo at 18 pt.
    ///
    /// - Parameter bytes: The image file (SVG, ICO, PNG, …).
    /// - Returns: The image, or `nil` when `NSImage` cannot read it or it has no size.
    static func image(from bytes: Data) -> NSImage? {
        guard let decoded = NSImage(data: bytes), decoded.size.width > 0, decoded.size.height > 0 else {
            return nil
        }
        let reps: [NSImageRep] = decoded.representations
        guard reps.count > 1, let largest = reps.max(by: { pixelArea(of: $0) < pixelArea(of: $1) }) else {
            return decoded
        }
        let image: NSImage = NSImage(size: largest.size)
        image.addRepresentation(largest)
        return image
    }

    /// A representation's pixel area (its point size for vector ones).
    ///
    /// - Parameter rep: The representation.
    /// - Returns: Width times height.
    private static func pixelArea(of rep: NSImageRep) -> Int {
        let width: Int = rep.pixelsWide > 0 ? rep.pixelsWide : Int(rep.size.width)
        let height: Int = rep.pixelsHigh > 0 ? rep.pixelsHigh : Int(rep.size.height)
        return width * height
    }
}
