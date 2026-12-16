import Foundation
import ImageIO

/// A width written after an inline image's reference: a number of pixels
/// (`{width=240}`) or Best fit (`{width=fit}`).
public enum InlineImageWidth: Equatable, Sendable, ExpressibleByIntegerLiteral {
    /// So many pixels wide.
    case pixels(Int)
    /// Best fit: as wide as the reader's window allows, never wider than
    /// the image itself.
    case fit

    /// What Best fit is written as.
    static let fitWord: String = "fit"

    /// A width in pixels from a literal number.
    ///
    /// - Parameter value: The pixels.
    public init(integerLiteral value: Int) {
        self = .pixels(value)
    }
}

/// The sizes the image size menu offers for an inline image (Figma "Image
/// size menu" 590:76377): Small 240 px, Medium 400 px, Large 640 px, Best
/// fit, which follows the reader's window, and Original, the image's own
/// width. A size is how wide the image is shown
/// in the message; the file is sent as it is. It is written into the
/// Markdown right after the image's reference, as `{width=240}` or
/// `{width=fit}`; Original writes nothing.
public enum InlineImageSize: String, CaseIterable, Sendable {
    /// 240 px wide.
    case small
    /// 400 px wide.
    case medium
    /// 640 px wide.
    case large
    /// As wide as the reader's window allows, never wider than the image.
    case fit
    /// As wide as the image itself (no width is written).
    case original

    /// The widths, in pixels, that `{width=N}` may hold; the core reads the same range.
    public static let widthRange: ClosedRange<Int> = 1...4096

    /// The name in the menu and on the pop-up button.
    public var title: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .fit: return "Best fit"
        case .original: return "Original"
        }
    }

    /// The width written into the Markdown; `nil` for Original.
    public var width: InlineImageWidth? {
        switch self {
        case .small: return 240
        case .medium: return 400
        case .large: return 640
        case .fit: return .fit
        case .original: return nil
        }
    }

    /// The size a written width stands for.
    ///
    /// - Parameter width: The width in the Markdown, or `nil` when none is written.
    /// - Returns: The size, or `nil` for a width typed by hand that is none of the menu's.
    public static func size(width: InlineImageWidth?) -> InlineImageSize? {
        allCases.first { $0.width == width }
    }

    /// What the pop-up button reads for a written width: the size's name,
    /// or the number for a width typed by hand ("300 px").
    ///
    /// - Parameter width: The width in the Markdown, or `nil` when none is written.
    /// - Returns: The label.
    public static func label(width: InlineImageWidth?) -> String {
        if let size = size(width: width) {
            return size.title
        }
        switch width {
        case .pixels(let pixels):
            return Self.pixels(pixels)
        case .fit:
            return InlineImageSize.fit.title
        case nil:
            return InlineImageSize.original.title
        }
    }

    /// The width a size is shown with at the right of its menu line.
    ///
    /// - Parameter original: The image's own width in pixels.
    /// - Returns: The text ("240 px"), or `nil` for Best fit, which has no number.
    public func caption(original: Int) -> String? {
        switch width {
        case .pixels(let pixels):
            return Self.pixels(pixels)
        case .fit:
            return nil
        case nil:
            return Self.pixels(original)
        }
    }

    /// A width as the menu writes it: "240 px".
    ///
    /// - Parameter width: The width in pixels.
    /// - Returns: The text.
    public static func pixels(_ width: Int) -> String {
        "\(width) px"
    }
}

/// A request to the editor to give an inline image a width, made by the
/// attachment chip's size menu. The editor applies it as one undoable edit;
/// each request has a new id, so it is applied once.
public struct InlineImageSizeRequest: Equatable, Sendable {
    /// Identifies the request.
    public let id: Int
    /// The image's content id.
    public let cid: String
    /// The width to write, or `nil` to remove a written width (Original).
    public let width: InlineImageWidth?

    /// Create a request.
    ///
    /// - Parameters:
    ///   - id: Its identity.
    ///   - cid: The image's content id.
    ///   - width: The width to write, or `nil` for Original.
    public init(id: Int, cid: String, width: InlineImageWidth?) {
        self.id = id
        self.cid = cid
        self.width = width
    }
}

/// Reads how wide an image file is.
public enum InlineImagePixels {
    /// The width of an image in pixels, as it is shown (an image stored
    /// turned on its side counts by its shown width). Only the file's
    /// header is read.
    ///
    /// - Parameter data: The image file's bytes.
    /// - Returns: The width, or `nil` when the bytes are not an image.
    public static func width(of data: Data) -> Int? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else {
            return nil
        }
        // EXIF orientations 5 to 8 show the image turned by a quarter.
        let orientation: Int = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
        return (5...8).contains(orientation) ? height : width
    }
}
