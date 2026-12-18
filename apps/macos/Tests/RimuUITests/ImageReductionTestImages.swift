import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import RimuUI

/// Makes the image files the "Reduce file size" tests reduce. Every image
/// is drawn here; none comes from a mail store.
enum ImageReductionTestImages {
    /// A picture with enough detail that its file is not tiny: stripes of
    /// colour with deterministic noise over them.
    ///
    /// - Parameters:
    ///   - width: Pixels across.
    ///   - height: Pixels down.
    ///   - alpha: Whether the picture has transparency.
    ///   - colorSpace: The colour space; sRGB unless given.
    /// - Returns: The picture.
    static func picture(
        width: Int, height: Int, alpha: Bool = false, colorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.sRGB)
    ) throws -> CGImage {
        let info: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
        let context: CGContext = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: try XCTUnwrap(colorSpace), bitmapInfo: info.rawValue))
        let pixels: UnsafeMutablePointer<UInt8> = try XCTUnwrap(context.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
        var seed: UInt32 = 12345
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise: UInt8 = UInt8(truncatingIfNeeded: seed >> 26)
                let offset: Int = (y * width + x) * 4
                pixels[offset] = UInt8(truncatingIfNeeded: (x * 255 / max(width, 1)) / 2) &+ noise
                pixels[offset + 1] = UInt8(truncatingIfNeeded: (y * 255 / max(height, 1)) / 2) &+ noise
                pixels[offset + 2] = 96 &+ noise
                pixels[offset + 3] = alpha && x < width / 4 ? 0 : 255
                if alpha && x < width / 4 {
                    // Premultiplied: clear pixels are all zero.
                    pixels[offset] = 0
                    pixels[offset + 1] = 0
                    pixels[offset + 2] = 0
                }
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    /// An image file.
    ///
    /// - Parameters:
    ///   - image: The picture.
    ///   - type: The file type.
    ///   - properties: What to write with it (orientation, EXIF, GPS, quality).
    /// - Returns: The file's bytes.
    static func file(_ image: CGImage, as type: UTType, properties: [CFString: Any] = [:]) throws -> Data {
        let data: NSMutableData = NSMutableData()
        let destination: CGImageDestination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// A photo as a camera writes it: a JPEG at high quality.
    ///
    /// - Parameters:
    ///   - width: Pixels across.
    ///   - height: Pixels down.
    ///   - properties: More to write with it.
    /// - Returns: The file's bytes.
    static func photo(width: Int, height: Int, properties: [CFString: Any] = [:]) throws -> Data {
        var all: [CFString: Any] = properties
        all[kCGImageDestinationLossyCompressionQuality] = 0.95
        return try file(try picture(width: width, height: height), as: .jpeg, properties: all)
    }

    /// An animated GIF of two frames.
    ///
    /// - Returns: The file's bytes.
    static func animatedGIF() throws -> Data {
        let data: NSMutableData = NSMutableData()
        let destination: CGImageDestination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 2, nil))
        for _ in 0..<2 {
            CGImageDestinationAddImage(destination, try picture(width: 40, height: 30), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// The properties of an image file's first picture.
    ///
    /// - Parameter data: The file's bytes.
    /// - Returns: The properties.
    static func properties(of data: Data) throws -> [CFString: Any] {
        let source: CGImageSource = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// The decoded first picture of an image file.
    ///
    /// - Parameter data: The file's bytes.
    /// - Returns: The picture.
    static func decoded(_ data: Data) throws -> CGImage {
        let source: CGImageSource = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// The type of an image file.
    ///
    /// - Parameter data: The file's bytes.
    /// - Returns: The uniform type.
    static func type(of data: Data) throws -> UTType {
        let source: CGImageSource = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(UTType(try XCTUnwrap(CGImageSourceGetType(source) as String?)))
    }
}
