import CoreGraphics
import Foundation
import ImageIO
import RimuCore

/// The pages of a scanned file as pictures of a size text can be read in.
///
/// The files come from strangers, so a page is never decoded at the size it
/// claims: a picture is opened scaled down, a PDF page is drawn into a
/// bitmap of a bounded size. One page is in memory at a time.
struct ScanPages {
    /// The longest side of a page's picture, in pixels: a sheet of A4 at
    /// about 300 dots per inch. Small print stays readable.
    static let longestSide: Int = 3_500
    /// The dots per inch PDF pages are drawn at, within `longestSide`.
    static let resolution: CGFloat = 300

    /// Where the pages come from.
    private enum Source {
        /// A picture file; a TIFF may hold several.
        case picture(CGImageSource)
        /// A PDF.
        case pdf(CGPDFDocument)
    }

    /// The opened file.
    private let source: Source
    /// How many pages to read.
    let count: Int

    /// Open a file.
    ///
    /// - Parameter file: The file. Of an animation only the first picture is
    ///   read; the other pictures of a TIFF are its pages.
    /// - Returns: `nil` when the system cannot open it, it has no pages, or
    ///   it needs a password.
    init?(file: ScannedFile) {
        let pages: Int
        switch file.kind {
        case .picture:
            guard let picture = CGImageSourceCreateWithData(file.data as CFData, nil) else {
                return nil
            }
            source = .picture(picture)
            let pictures: Int = CGImageSourceGetCount(picture)
            pages = file.mime == "image/tiff" ? pictures : min(1, pictures)
        case .pdf:
            guard let provider = CGDataProvider(data: file.data as CFData), let document = CGPDFDocument(provider),
                document.isUnlocked
            else {
                return nil
            }
            source = .pdf(document)
            pages = document.numberOfPages
        }
        count = min(pages, Int(file.maxPages))
        guard count > 0 else {
            return nil
        }
    }

    /// One page, upright.
    ///
    /// - Parameter index: The page, from 0.
    /// - Returns: Its picture, or `nil` when it cannot be read.
    func image(at index: Int) -> CGImage? {
        switch source {
        case .picture(let picture):
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.longestSide,
            ]
            return CGImageSourceCreateThumbnailAtIndex(picture, index, options as CFDictionary)
        case .pdf(let document):
            return document.page(at: index + 1).flatMap(Self.draw)
        }
    }

    /// Draw a PDF page in gray on white.
    ///
    /// - Parameter page: The page.
    /// - Returns: Its picture, or `nil` when the page has no size.
    private static func draw(_ page: CGPDFPage) -> CGImage? {
        let box: CGRect = page.getBoxRect(.cropBox)
        let isTurned: Bool = page.rotationAngle % 180 != 0
        let size: CGSize = isTurned ? CGSize(width: box.height, height: box.width) : box.size
        let longest: CGFloat = max(size.width, size.height)
        guard size.width > 0, size.height > 0, longest.isFinite else {
            return nil
        }
        let scale: CGFloat = min(resolution / 72, CGFloat(longestSide) / longest)
        let width: Int = max(1, Int(size.width * scale))
        let height: Int = max(1, Int(size.height * scale))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else {
            return nil
        }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        // The transform turns and moves the page; it would not enlarge it.
        context.concatenate(
            page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        context.clip(to: box)
        context.drawPDFPage(page)
        return context.makeImage()
    }
}
