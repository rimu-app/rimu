import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import RimuUI

/// The rules of "Reduce file size": how far an image is scaled, which file
/// type the copy has, what it keeps and drops, and what is not reduced.
final class ImageReductionTests: XCTestCase {
    /// Shorthand for the test images.
    private typealias Images = ImageReductionTestImages

    // MARK: Limits

    /// An image shown at a width in pixels is limited to twice that width;
    /// Best fit, Original and an attached image to 2000 on the longer side.
    func testTheLimitFollowsTheShownWidth() {
        XCTAssertEqual(InlineImageSize.allCases.map { ImageReductionLimit.shown(width: $0.width) }, [
            .width(480), .width(800), .width(1280), .longSide(2000), .longSide(2000),
        ])
        XCTAssertEqual(ImageReductionLimit.shown(width: 300), .width(600), "a width typed by hand")
        XCTAssertEqual(ImageReductionLimit.attached, .longSide(2000))
    }

    /// The scaled size keeps the proportions and is never larger than the image.
    func testTheScaledSizeKeepsProportionsAndNeverGrows() {
        XCTAssertTrue(ImageReductionLimit.width(480).size(width: 2960, height: 1380) == (480, 224))
        XCTAssertTrue(ImageReductionLimit.width(480).size(width: 300, height: 4000) == (300, 4000), "narrow enough already")
        XCTAssertTrue(ImageReductionLimit.width(480).size(width: 480, height: 100) == (480, 100))
        XCTAssertTrue(ImageReductionLimit.longSide(2000).size(width: 4032, height: 3024) == (2000, 1500))
        XCTAssertTrue(ImageReductionLimit.longSide(2000).size(width: 3024, height: 4032) == (1500, 2000), "the longer side counts")
        XCTAssertTrue(ImageReductionLimit.longSide(2000).size(width: 1480, height: 690) == (1480, 690), "never scaled up")
        XCTAssertTrue(ImageReductionLimit.longSide(2000).size(width: 0, height: 0) == (0, 0))
        XCTAssertTrue(ImageReductionLimit.width(10).size(width: 4000, height: 2) == (10, 1), "at least one pixel")
    }

    // MARK: File type

    /// A PNG, a GIF and anything with transparency stay PNG; a photo becomes a JPEG.
    func testTheFormatFollowsTheSourceAndItsTransparency() {
        let expected: [(UTType, Bool, ReducedImageFormat)] = [
            (.png, false, .png), (.png, true, .png), (.gif, false, .png), (.gif, true, .png),
            (.jpeg, false, .jpeg), (.heic, false, .jpeg), (.heif, false, .jpeg), (.tiff, false, .jpeg),
            (.webP, false, .jpeg), (.bmp, false, .jpeg),
            (.heic, true, .png), (.tiff, true, .png), (.webP, true, .png),
        ]
        for (source, alpha, format) in expected {
            XCTAssertEqual(ReducedImageFormat.reducing(source, hasAlpha: alpha), format, "\(source.identifier) alpha \(alpha)")
        }
    }

    /// Every format has a MIME type and an extension.
    func testEveryFormatHasItsNames() {
        for format in ReducedImageFormat.allCases {
            switch format {
            case .png:
                XCTAssertEqual([format.mime, format.filenameExtension], ["image/png", "png"])
            case .jpeg:
                XCTAssertEqual([format.mime, format.filenameExtension], ["image/jpeg", "jpg"])
            }
        }
    }

    /// The file keeps its name unless its type changed; then the extension follows.
    func testTheNameFollowsTheType() {
        let jpeg: ReducedImage = ReducedImage(data: Data(), format: .jpeg)
        let png: ReducedImage = ReducedImage(data: Data(), format: .png)
        XCTAssertEqual(jpeg.filename(for: "IMG_2041.heic"), "IMG_2041.jpg")
        XCTAssertEqual(jpeg.filename(for: "IMG_2041.jpg"), "IMG_2041.jpg")
        XCTAssertEqual(jpeg.filename(for: "IMG_2041.JPEG"), "IMG_2041.JPEG", "already a JPEG's name")
        XCTAssertEqual(jpeg.filename(for: "scan.v2.tiff"), "scan.v2.jpg")
        XCTAssertEqual(jpeg.filename(for: "photo"), "photo.jpg", "no extension")
        XCTAssertEqual(png.filename(for: "Pasted image.png"), "Pasted image.png")
        XCTAssertEqual(png.filename(for: "logo.gif"), "logo.png")
    }

    // MARK: The copy

    /// A photo is scaled to 2000 on its longer side and saved as a smaller JPEG.
    func testAPhotoBecomesASmallerJPEG() throws {
        let photo: Data = try Images.photo(width: 2600, height: 1300)
        guard case .reduced(let copy) = ImageReducer.reduce(photo, limit: .attached) else {
            return XCTFail("not reduced")
        }
        XCTAssertEqual(copy.format, .jpeg)
        XCTAssertEqual(try Images.type(of: copy.data), .jpeg)
        XCTAssertLessThan(copy.data.count, photo.count)
        let image: CGImage = try Images.decoded(copy.data)
        XCTAssertEqual([image.width, image.height], [2000, 1000])
    }

    /// An image shown at a width is scaled to twice that width.
    func testAnImageShownAtAWidthIsScaledToTwiceIt() throws {
        let photo: Data = try Images.photo(width: 1200, height: 900)
        guard case .reduced(let copy) = ImageReducer.reduce(photo, limit: .shown(width: 240)) else {
            return XCTFail("not reduced")
        }
        let image: CGImage = try Images.decoded(copy.data)
        XCTAssertEqual([image.width, image.height], [480, 360])
    }

    /// An image inside the limit keeps its pixels (it is only saved again).
    func testAnImageInsideTheLimitKeepsItsPixels() throws {
        let photo: Data = try Images.photo(width: 600, height: 400)
        guard case .reduced(let copy) = ImageReducer.reduce(photo, limit: .attached) else {
            return XCTFail("a JPEG at quality 0.8 is smaller than one at 0.95")
        }
        let image: CGImage = try Images.decoded(copy.data)
        XCTAssertEqual([image.width, image.height], [600, 400])
    }

    /// A PNG with transparency stays a PNG with transparency.
    func testAPNGWithTransparencyStaysAPNG() throws {
        let png: Data = try Images.file(try Images.picture(width: 1600, height: 800, alpha: true), as: .png)
        guard case .reduced(let copy) = ImageReducer.reduce(png, limit: .shown(width: 400)) else {
            return XCTFail("not reduced")
        }
        XCTAssertEqual(copy.format, .png)
        XCTAssertEqual(try Images.type(of: copy.data), .png)
        let image: CGImage = try Images.decoded(copy.data)
        XCTAssertEqual(image.width, 800)
        XCTAssertTrue(ImageReducer.hasAlpha(image))
    }

    /// A PNG without transparency (a screenshot) stays a PNG too.
    func testAScreenshotStaysAPNG() throws {
        let png: Data = try Images.file(try Images.picture(width: 1600, height: 800), as: .png)
        guard case .reduced(let copy) = ImageReducer.reduce(png, limit: .shown(width: 240)) else {
            return XCTFail("not reduced")
        }
        XCTAssertEqual(copy.format, .png)
    }

    /// A TIFF without transparency becomes a JPEG; one with it a PNG.
    func testATIFFFollowsItsTransparency() throws {
        let opaque: Data = try Images.file(try Images.picture(width: 900, height: 600), as: .tiff)
        guard case .reduced(let photo) = ImageReducer.reduce(opaque, limit: .attached) else {
            return XCTFail("not reduced")
        }
        XCTAssertEqual(photo.format, .jpeg)
        let clear: Data = try Images.file(try Images.picture(width: 900, height: 600, alpha: true), as: .tiff)
        guard case .reduced(let drawing) = ImageReducer.reduce(clear, limit: .attached) else {
            return XCTFail("not reduced")
        }
        XCTAssertEqual(drawing.format, .png)
    }

    /// A photo stored on its side comes out upright, with no turn left to apply.
    func testAPhotoStoredOnItsSideComesOutUpright() throws {
        // Stored 1200 by 800, shown turned by a quarter: 800 by 1200.
        let photo: Data = try Images.photo(width: 1200, height: 800, properties: [kCGImagePropertyOrientation: 6])
        XCTAssertEqual(InlineImagePixels.width(of: photo), 800)
        guard case .reduced(let copy) = ImageReducer.reduce(photo, limit: .shown(width: 200)) else {
            return XCTFail("not reduced")
        }
        let image: CGImage = try Images.decoded(copy.data)
        XCTAssertEqual([image.width, image.height], [400, 600], "twice the shown width, portrait")
        let properties: [CFString: Any] = try Images.properties(of: copy.data)
        XCTAssertEqual((properties[kCGImagePropertyOrientation] as? Int) ?? 1, 1)
    }

    /// The copy leaves out where the photo was taken and keeps the camera's details.
    func testTheCopyDropsThePlaceAndKeepsTheCamera() throws {
        let photo: Data = try Images.photo(
            width: 1600, height: 1200,
            properties: [
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 59.33, kCGImagePropertyGPSLatitudeRef: "N",
                    kCGImagePropertyGPSLongitude: 18.06, kCGImagePropertyGPSLongitudeRef: "E",
                ] as [CFString: Any],
                kCGImagePropertyExifDictionary: [
                    kCGImagePropertyExifLensModel: "Test lens 35mm", kCGImagePropertyExifDateTimeOriginal: "2026:11:20 10:00:00",
                ] as [CFString: Any],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test camera"] as [CFString: Any],
            ])
        XCTAssertNotNil(try Images.properties(of: photo)[kCGImagePropertyGPSDictionary], "the original has a place")
        guard case .reduced(let copy) = ImageReducer.reduce(photo, limit: .shown(width: 400)) else {
            return XCTFail("not reduced")
        }
        let properties: [CFString: Any] = try Images.properties(of: copy.data)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        let exif: [CFString: Any] = try XCTUnwrap(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifLensModel] as? String, "Test lens 35mm")
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, "2026:11:20 10:00:00")
        XCTAssertEqual(exif[kCGImagePropertyExifPixelXDimension] as? Int, 800, "the recorded size is the copy's")
        let tiff: [CFString: Any] = try XCTUnwrap(properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        XCTAssertEqual(tiff[kCGImagePropertyTIFFModel] as? String, "Test camera")
    }

    /// The copy is in the image's own colour profile.
    func testTheCopyKeepsTheColourProfile() throws {
        let wide: CGColorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let photo: Data = try Images.file(
            try Images.picture(width: 1600, height: 1200, colorSpace: wide), as: .jpeg,
            properties: [kCGImageDestinationLossyCompressionQuality: 0.95])
        guard case .reduced(let copy) = ImageReducer.reduce(photo, limit: .shown(width: 400)) else {
            return XCTFail("not reduced")
        }
        XCTAssertEqual(try Images.decoded(copy.data).colorSpace?.name, CGColorSpace.displayP3)
        XCTAssertEqual(try Images.properties(of: copy.data)[kCGImagePropertyProfileName] as? String, "Display P3")
    }

    // MARK: Not reduced

    /// A copy that is not smaller is not used.
    func testACopyThatIsNotSmallerIsNotUsed() throws {
        // A small JPEG at low quality: saving it again at 0.8 makes it larger.
        let small: Data = try Images.file(
            try Images.picture(width: 200, height: 150), as: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.2])
        XCTAssertTrue(ImageReducer.offers(small), "it is offered until measured")
        XCTAssertEqual(ImageReducer.reduce(small, limit: .attached), .noSaving)
    }

    /// Animated images, SVG and files that are not images are not offered.
    func testWhatCannotBeReducedIsNotOffered() throws {
        let animated: Data = try Images.animatedGIF()
        let svg: Data = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"/>".utf8)
        let cut: Data = try Images.photo(width: 400, height: 300).prefix(10)
        for (name, data) in [("animated GIF", animated), ("SVG", svg), ("PDF", Data("%PDF-1.4".utf8)), ("cut off", cut), ("empty", Data())] {
            XCTAssertFalse(ImageReducer.offers(data), name)
            XCTAssertEqual(ImageReducer.reduce(data, limit: .attached), .unsupported, name)
        }
    }

    /// A still GIF is offered and becomes a PNG.
    func testAStillGIFBecomesAPNG() throws {
        let gif: Data = try Images.file(try Images.picture(width: 1200, height: 900), as: .gif)
        XCTAssertTrue(ImageReducer.offers(gif))
        switch ImageReducer.reduce(gif, limit: .shown(width: 100)) {
        case .reduced(let copy):
            XCTAssertEqual(copy.format, .png)
            XCTAssertEqual(try Images.decoded(copy.data).width, 200)
        case .noSaving:
            break  // A GIF of 256 colours can be smaller than its PNG; then it is sent as it is.
        case .unsupported:
            XCTFail("a still GIF can be reduced")
        }
    }
}
