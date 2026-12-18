import Foundation
import ImageIO
import UniformTypeIdentifiers

/// How far "Reduce file size" scales an image down. The image is never
/// scaled up: one already inside the limit keeps its pixels.
public enum ImageReductionLimit: Hashable, Sendable {
    /// At most so many pixels wide (an image shown in the text at a width
    /// in pixels: twice that width, so it stays sharp on a Retina screen).
    case width(Int)
    /// At most so many pixels on its longer side (an image shown at Best
    /// fit or at its own size, and an attached image).
    case longSide(Int)

    /// The longer side of an image whose shown width is not a number of pixels.
    public static let defaultLongSide: Int = 2000
    /// How many pixels of the file one shown pixel gets.
    public static let shownScale: Int = 2

    /// The limit of an image shown in the text.
    ///
    /// - Parameter width: The width written for the image, or `nil` for
    ///   none (Original).
    /// - Returns: Twice a width in pixels; 2000 on the longer side for
    ///   Best fit and Original.
    public static func shown(width: InlineImageWidth?) -> ImageReductionLimit {
        switch width {
        case .pixels(let pixels):
            return .width(pixels * shownScale)
        case .fit, nil:
            return .longSide(defaultLongSide)
        }
    }

    /// The limit of an image that is attached and not shown in the text.
    public static let attached: ImageReductionLimit = .longSide(defaultLongSide)

    /// The size an image is scaled to.
    ///
    /// - Parameters:
    ///   - width: The image's width in pixels, as it is shown.
    ///   - height: The image's height in pixels, as it is shown.
    /// - Returns: The width and height of the reduced copy: the same
    ///   proportions, never larger than the image.
    public func size(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else {
            return (width, height)
        }
        let scale: Double
        switch self {
        case .width(let limit):
            scale = Double(limit) / Double(width)
        case .longSide(let limit):
            scale = Double(limit) / Double(max(width, height))
        }
        guard scale < 1 else {
            return (width, height)
        }
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }
}

/// The file type of a reduced copy.
public enum ReducedImageFormat: String, CaseIterable, Sendable {
    /// PNG: for images with transparency, and for PNG and GIF files
    /// (screenshots, drawings).
    case png
    /// JPEG at quality 0.8: for photos (JPEG, HEIC, TIFF and other files
    /// without transparency).
    case jpeg

    /// The MIME type.
    public var mime: String {
        switch self {
        case .png: return "image/png"
        case .jpeg: return "image/jpeg"
        }
    }

    /// The file name extension a renamed file gets.
    public var filenameExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        }
    }

    /// The uniform type.
    var type: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        }
    }

    /// The format of the reduced copy of an image.
    ///
    /// - Parameters:
    ///   - source: The file's type.
    ///   - hasAlpha: Whether the image has transparency.
    /// - Returns: PNG for a PNG or GIF file and for any image with
    ///   transparency; JPEG otherwise.
    public static func reducing(_ source: UTType, hasAlpha: Bool) -> ReducedImageFormat {
        if hasAlpha || source.conforms(to: .png) || source.conforms(to: .gif) {
            return .png
        }
        return .jpeg
    }
}

/// A smaller copy of an image, as it is sent.
public struct ReducedImage: Equatable, Sendable {
    /// The file's bytes.
    public let data: Data
    /// The file type.
    public let format: ReducedImageFormat

    /// Create a reduced copy.
    ///
    /// - Parameters:
    ///   - data: The file's bytes.
    ///   - format: The file type.
    public init(data: Data, format: ReducedImageFormat) {
        self.data = data
        self.format = format
    }

    /// The name the reduced copy is sent under: the file's own name, with
    /// the extension of the new type when the type changed ("IMG_1.heic"
    /// becomes "IMG_1.jpg"; "photo.jpeg" stays).
    ///
    /// - Parameter filename: The original file's name.
    /// - Returns: The name to send.
    public func filename(for filename: String) -> String {
        let name: NSString = filename as NSString
        let current: String = name.pathExtension
        if let type = UTType(filenameExtension: current), type.conforms(to: format.type) {
            return filename
        }
        let stem: String = current.isEmpty ? filename : name.deletingPathExtension
        return "\(stem).\(format.filenameExtension)"
    }
}

/// What reducing an image came to.
public enum ImageReductionOutcome: Equatable, Sendable {
    /// The file cannot be reduced (not a still image the Mac can read):
    /// the option is not offered.
    case unsupported
    /// The reduced copy would not be smaller: the original is sent.
    case noSaving
    /// The smaller copy to send.
    case reduced(ReducedImage)
}

/// Makes the smaller copy of an image for "Reduce file size".
///
/// The copy is scaled down to an `ImageReductionLimit` (never up), turned
/// the way the image is shown, in the image's own colour profile. A photo
/// becomes a JPEG at quality 0.8; an image with transparency, a PNG and a
/// still GIF become a PNG. The camera's details (EXIF, TIFF, IPTC) are
/// kept, the place the photo was taken (GPS) is left out. Animated images,
/// files with several pictures, SVG and anything the Mac cannot read are
/// not reduced.
public enum ImageReducer {
    /// The JPEG quality of a reduced photo.
    public static let jpegQuality: Double = 0.8

    /// The file types that can be reduced.
    static let sourceTypes: [UTType] = [.png, .jpeg, .heic, .heif, .tiff, .gif, .webP, .bmp]

    /// Whether "Reduce file size" is offered for a file. Only the file's
    /// header is read.
    ///
    /// - Parameter data: The file's bytes.
    /// - Returns: `true` for a still image of a type that can be reduced.
    public static func offers(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return false
        }
        return description(of: source) != nil
    }

    /// Make the smaller copy of an image (blocking; call off the main thread).
    ///
    /// - Parameters:
    ///   - data: The image file's bytes.
    ///   - limit: How far to scale it down.
    /// - Returns: The copy; `.noSaving` when it would not be smaller than
    ///   the file; `.unsupported` for a file that cannot be reduced.
    public static func reduce(_ data: Data, limit: ImageReductionLimit) -> ImageReductionOutcome {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let described = description(of: source) else {
            return .unsupported
        }
        let target: (width: Int, height: Int) = limit.size(width: described.width, height: described.height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            // Turns the pixels the way the image is shown.
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(target.width, target.height),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return .unsupported
        }
        let format: ReducedImageFormat = .reducing(described.type, hasAlpha: hasAlpha(image))
        let output: NSMutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, format.type.identifier as CFString, 1, nil) else {
            return .unsupported
        }
        let properties: [CFString: Any] = keptProperties(of: source, width: image.width, height: image.height, format: format)
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return .unsupported
        }
        let reduced: Data = output as Data
        return reduced.count < data.count ? .reduced(ReducedImage(data: reduced, format: format)) : .noSaving
    }

    /// What the header of a file that can be reduced says.
    struct Description {
        /// The file's type.
        let type: UTType
        /// The width in pixels, as the image is shown.
        let width: Int
        /// The height in pixels, as the image is shown.
        let height: Int
    }

    /// Read the header of an image file.
    ///
    /// - Parameter source: The file.
    /// - Returns: Its type and shown size, or `nil` for a file that cannot
    ///   be reduced: of another type, with more than one picture (an
    ///   animation), or without a size.
    static func description(of source: CGImageSource) -> Description? {
        guard let identifier = CGImageSourceGetType(source) as String?, let type = UTType(identifier),
            sourceTypes.contains(where: { type.conforms(to: $0) }), CGImageSourceGetCount(source) == 1,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else {
            return nil
        }
        // EXIF orientations 5 to 8 show the image turned by a quarter.
        let orientation: Int = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
        let turned: Bool = (5...8).contains(orientation)
        return Description(type: type, width: turned ? height : width, height: turned ? width : height)
    }

    /// Whether a decoded image has transparency.
    ///
    /// - Parameter image: The image.
    /// - Returns: `true` when its pixels carry an alpha value.
    static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        @unknown default:
            // An alpha kind added later: PNG keeps whatever it holds.
            return true
        }
    }

    /// The details of the original that the reduced copy keeps: the
    /// camera's (EXIF, TIFF, IPTC) and the resolution, with the
    /// orientation set upright (the pixels are already turned) and the
    /// recorded size set to the copy's. The place the photo was taken
    /// (GPS) is not among them.
    ///
    /// - Parameters:
    ///   - source: The original file.
    ///   - width: The copy's width in pixels.
    ///   - height: The copy's height in pixels.
    ///   - format: The copy's file type.
    /// - Returns: The properties to write with the copy.
    static func keptProperties(of source: CGImageSource, width: Int, height: Int, format: ReducedImageFormat) -> [CFString: Any] {
        let original: [CFString: Any] = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        var kept: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight, kCGImagePropertyIPTCDictionary] {
            kept[key] = original[key]
        }
        if var exif = original[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = width
            exif[kCGImagePropertyExifPixelYDimension] = height
            kept[kCGImagePropertyExifDictionary] = exif
        }
        if var tiff = original[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            kept[kCGImagePropertyTIFFDictionary] = tiff
        }
        switch format {
        case .jpeg:
            kept[kCGImageDestinationLossyCompressionQuality] = jpegQuality
        case .png:
            break
        }
        return kept
    }
}
