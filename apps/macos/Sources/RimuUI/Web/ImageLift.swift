import CoreGraphics
import Foundation
import ImageIO

/// The pixel rule that makes dark artwork readable on a darkened mail: a
/// picture with transparency and dark grey ink (a black logo, a dark
/// wordmark beside a colour mark) has that ink lifted to light, and nothing
/// else in it changes. Photos, opaque pictures, light artwork, JPEGs and
/// animations are left as they are.
///
/// It is the rule of the darken script's `liftImage` (which still handles
/// `data:` pictures on a canvas), done natively for the pictures a canvas
/// may not read. Pixels are 8-bit RGBA, not premultiplied.
public enum ImageLift {
    /// The most pixels a picture may have to be looked at.
    public static let maxPixels: Int = 4_000_000
    /// About how many pixels are sampled to decide.
    static let sampleCount: Int = 20_000

    /// Decide whether a picture is transparent artwork with dark ink: of the
    /// sampled pixels more than 5% are transparent (alpha below 128), and of
    /// the opaque ones at least 5% are dark greys (the mean of the largest
    /// and smallest channel below 90, their difference below 60).
    ///
    /// - Parameter rgba: The pixels, four bytes each (red, green, blue,
    ///   alpha), not premultiplied.
    /// - Returns: Whether `apply` should run on them.
    public static func shouldLift(rgba: [UInt8]) -> Bool {
        let pixels: Int = rgba.count / 4
        let step: Int = max(1, pixels / sampleCount)
        var clear: Int = 0
        var opaque: Int = 0
        var dark: Int = 0
        var pixel: Int = 0
        while pixel < pixels {
            let offset: Int = pixel * 4
            pixel += step
            if rgba[offset + 3] < 128 {
                clear += 1
                continue
            }
            opaque += 1
            let high: Int = Int(max(rgba[offset], rgba[offset + 1], rgba[offset + 2]))
            let low: Int = Int(min(rgba[offset], rgba[offset + 1], rgba[offset + 2]))
            if Double(high + low) / 2 < 90, high - low < 60 {
                dark += 1
            }
        }
        guard opaque > 0 else { return false }
        return Double(clear) / Double(clear + opaque) > 0.05 && Double(dark) / Double(opaque) >= 0.05
    }

    /// Lift the dark greys: every pixel that is not fully transparent gets
    /// `weight × (255 − (max + min)) × 0.92` added to each colour channel,
    /// where `weight` is `clamp((110 − (max + min) / 2) / 40) × clamp((70 −
    /// (max − min)) / 30)`: 1 for near-black greys, 0 for anything light or
    /// colourful, a ramp between. Alpha is untouched.
    ///
    /// - Parameter rgba: The pixels, changed in place.
    public static func apply(rgba: inout [UInt8]) {
        var offset: Int = 0
        while offset + 3 < rgba.count {
            defer { offset += 4 }
            guard rgba[offset + 3] > 0 else { continue }
            let high: Double = Double(max(rgba[offset], rgba[offset + 1], rgba[offset + 2]))
            let low: Double = Double(min(rgba[offset], rgba[offset + 1], rgba[offset + 2]))
            let weight: Double =
                min(1, max(0, (110 - (high + low) / 2) / 40)) * min(1, max(0, (70 - (high - low)) / 30))
            guard weight > 0 else { continue }
            let shift: Double = weight * (255 - (high + low)) * 0.92
            for channel in 0..<3 {
                rgba[offset + channel] = UInt8(min(255, max(0, Double(rgba[offset + channel]) + shift)))
            }
        }
    }

    /// Lift an encoded picture.
    ///
    /// - Parameter imageData: The picture's bytes in any format ImageIO reads.
    /// - Returns: The lifted picture as PNG of the same pixel size, or `nil`
    ///   when it is left alone: not decodable, a JPEG, animated (more than
    ///   one frame), over `maxPixels`, or not transparent artwork with dark
    ///   ink (`shouldLift`).
    public static func lifted(imageData: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
            CGImageSourceGetCount(source) == 1,
            let type = CGImageSourceGetType(source), (type as String) != "public.jpeg",
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            image.width > 0, image.height > 0, image.width * image.height <= maxPixels,
            var pixels = decode(image)
        else { return nil }
        guard shouldLift(rgba: pixels) else { return nil }
        apply(rgba: &pixels)
        return encode(rgba: pixels, width: image.width, height: image.height)
    }

    /// Read an image's pixels.
    ///
    /// - Parameter image: The image.
    /// - Returns: 8-bit sRGB RGBA, not premultiplied, or `nil` when it cannot be drawn.
    static func decode(_ image: CGImage) -> [UInt8]? {
        let width: Int = image.width
        let height: Int = image.height
        var pixels: [UInt8] = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // Core Graphics draws premultiplied; the rule works on plain values.
        var offset: Int = 0
        while offset < pixels.count {
            let alpha: Int = Int(pixels[offset + 3])
            if alpha > 0, alpha < 255 {
                for channel in 0..<3 {
                    pixels[offset + channel] = UInt8(min(255, (Int(pixels[offset + channel]) * 255 + alpha / 2) / alpha))
                }
            }
            offset += 4
        }
        return pixels
    }

    /// Write pixels as PNG.
    ///
    /// - Parameters:
    ///   - rgba: 8-bit sRGB RGBA, not premultiplied.
    ///   - width: The width in pixels.
    ///   - height: The height in pixels.
    /// - Returns: The PNG, or `nil` when it cannot be written.
    static func encode(rgba: [UInt8], width: Int, height: Int) -> Data? {
        guard rgba.count == width * height * 4, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: Data(rgba) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        let output: NSMutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
