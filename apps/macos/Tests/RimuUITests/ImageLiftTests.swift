import AppKit
import ImageIO
import RimuCore
import XCTest

@testable import RimuUI

/// Counts calls from any thread.
final class CallCounter: @unchecked Sendable {
    /// Guards `value`.
    private let lock: NSLock = NSLock()
    /// The calls so far.
    private var value: Int = 0

    /// Count one call.
    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    /// The calls so far.
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Test pictures for the lifting rule.
enum LiftFixtures {
    /// Paint a square picture pixel by pixel.
    ///
    /// - Parameters:
    ///   - size: The side in pixels.
    ///   - pixel: Gives the red, green, blue and alpha of the pixel at (x, y).
    /// - Returns: RGBA bytes, not premultiplied.
    static func pixels(size: Int, _ pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> [UInt8] {
        var rgba: [UInt8] = []
        rgba.reserveCapacity(size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let (red, green, blue, alpha) = pixel(x, y)
                rgba.append(contentsOf: [red, green, blue, alpha])
            }
        }
        return rgba
    }

    /// A black disc on transparent: a dark glyph.
    ///
    /// - Parameter size: The side in pixels.
    /// - Returns: RGBA bytes.
    static func blackGlyph(size: Int = 40) -> [UInt8] {
        pixels(size: size) { x, y in
            let dx: Int = x - size / 2
            let dy: Int = y - size / 2
            return dx * dx + dy * dy < (size / 3) * (size / 3) ? (0, 0, 0, 255) : (0, 0, 0, 0)
        }
    }

    /// A red mark at the left and a dark grey wordmark bar at the right, on transparent.
    ///
    /// - Parameter size: The side in pixels.
    /// - Returns: RGBA bytes.
    static func colourLogo(size: Int = 40) -> [UInt8] {
        pixels(size: size) { x, y in
            guard y >= size / 4, y < 3 * size / 4 else { return (0, 0, 0, 0) }
            if x < size / 3 { return (220, 40, 40, 255) }
            if x >= size / 2 { return (34, 34, 34, 255) }
            return (0, 0, 0, 0)
        }
    }

    /// PNG bytes of a square RGBA picture.
    ///
    /// - Parameters:
    ///   - rgba: The pixels.
    ///   - size: The side in pixels.
    /// - Returns: The PNG.
    static func png(_ rgba: [UInt8], size: Int = 40) throws -> Data {
        try XCTUnwrap(ImageLift.encode(rgba: rgba, width: size, height: size))
    }

    /// The pixel at (x, y) of an encoded picture.
    ///
    /// - Parameters:
    ///   - data: The encoded picture.
    ///   - x: The column.
    ///   - y: The row.
    /// - Returns: Red, green, blue and alpha, not premultiplied.
    static func pixel(of data: Data, x: Int, y: Int) throws -> [UInt8] {
        let source: CGImageSource = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image: CGImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let rgba: [UInt8] = try XCTUnwrap(ImageLift.decode(image))
        let offset: Int = (y * image.width + x) * 4
        return Array(rgba[offset..<offset + 4])
    }
}

/// The native lifting rule (`ImageLift`) and where its pictures come from (`ImageLifter`).
final class ImageLiftTests: XCTestCase {
    /// A black glyph on transparent becomes light; its shape (alpha) stays.
    func testBlackGlyphOnTransparentBecomesLight() throws {
        let source: Data = try LiftFixtures.png(LiftFixtures.blackGlyph())
        let lifted: Data = try XCTUnwrap(ImageLift.lifted(imageData: source))
        let ink: [UInt8] = try LiftFixtures.pixel(of: lifted, x: 20, y: 20)
        XCTAssertGreaterThan(ink[0], 220, "\(ink)")
        XCTAssertEqual(ink[0], ink[1])
        XCTAssertEqual(ink[1], ink[2])
        XCTAssertEqual(ink[3], 255)
        XCTAssertEqual(try LiftFixtures.pixel(of: lifted, x: 0, y: 0)[3], 0, "transparent stays transparent")
        let image: NSBitmapImageRep = try XCTUnwrap(NSBitmapImageRep(data: lifted))
        XCTAssertEqual(image.pixelsWide, 40)
        XCTAssertEqual(image.pixelsHigh, 40)
    }

    /// A colour mark keeps its colour exactly; the dark wordmark beside it becomes light.
    func testColourLogoKeepsItsColoursAndGetsLightText() throws {
        let lifted: Data = try XCTUnwrap(ImageLift.lifted(imageData: try LiftFixtures.png(LiftFixtures.colourLogo())))
        XCTAssertEqual(try LiftFixtures.pixel(of: lifted, x: 5, y: 20), [220, 40, 40, 255])
        let text: [UInt8] = try LiftFixtures.pixel(of: lifted, x: 30, y: 20)
        XCTAssertGreaterThan(text[0], 200, "\(text)")
        XCTAssertEqual(text[3], 255)
    }

    /// The weights of the rule: full for black, none for mid greys, colours and light pixels.
    func testRuleValues() {
        var pixels: [UInt8] = [0, 0, 0, 255, 34, 34, 34, 128, 128, 128, 128, 255, 20, 20, 120, 255, 250, 250, 250, 255, 10, 10, 10, 0]
        ImageLift.apply(rgba: &pixels)
        XCTAssertEqual(Array(pixels[0..<4]), [234, 234, 234, 255], "0 + 1 × 255 × 0.92")
        XCTAssertEqual(Array(pixels[4..<8]), [206, 206, 206, 128], "34 + 1 × (255 − 68) × 0.92; alpha kept")
        XCTAssertEqual(Array(pixels[8..<12]), [128, 128, 128, 255], "a mid grey is not ink")
        XCTAssertEqual(Array(pixels[12..<16]), [20, 20, 120, 255], "a dark colour is kept")
        XCTAssertEqual(Array(pixels[16..<20]), [250, 250, 250, 255])
        XCTAssertEqual(Array(pixels[20..<24]), [10, 10, 10, 0], "a fully transparent pixel is skipped")
    }

    /// An opaque picture with dark pixels (a photo) is left alone.
    func testOpaquePhotoIsUntouched() throws {
        let photo: [UInt8] = LiftFixtures.pixels(size: 40) { x, y in (UInt8(x * 6), UInt8(y * 6), 20, 255) }
        XCTAssertFalse(ImageLift.shouldLift(rgba: photo))
        XCTAssertNil(ImageLift.lifted(imageData: try LiftFixtures.png(photo)))
    }

    /// A light logo on transparent has nothing to lift.
    func testLightOnTransparentLogoIsUntouched() throws {
        let logo: [UInt8] = LiftFixtures.blackGlyph().enumerated().map { index, value in index % 4 == 3 ? value : 255 }
        XCTAssertFalse(ImageLift.shouldLift(rgba: logo))
        XCTAssertNil(ImageLift.lifted(imageData: try LiftFixtures.png(logo)))
    }

    /// JPEGs, animations and bytes that are no picture are left alone.
    func testJPEGAnimatedAndBrokenPicturesAreNotLifted() throws {
        let glyph: Data = try LiftFixtures.png(LiftFixtures.blackGlyph())
        let bitmap: NSBitmapImageRep = try XCTUnwrap(NSBitmapImageRep(data: glyph))
        let jpeg: Data = try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:]))
        XCTAssertNil(ImageLift.lifted(imageData: jpeg), "a JPEG")

        let frame: CGImage = try XCTUnwrap(bitmap.cgImage)
        let output: NSMutableData = NSMutableData()
        let destination: CGImageDestination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output, "com.compuserve.gif" as CFString, 2, nil))
        CGImageDestinationAddImage(destination, frame, nil)
        CGImageDestinationAddImage(destination, frame, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertNil(ImageLift.lifted(imageData: output as Data), "an animation of two frames")

        XCTAssertNil(ImageLift.lifted(imageData: Data("not a picture".utf8)))
        XCTAssertNil(ImageLift.lifted(imageData: Data()))
    }

    /// The core's two policies: only the one that lists `https:` allows remote images.
    func testRemoteImagesAreAllowedOnlyByThePolicy() {
        let head: String = "<head>\n<meta charset=\"utf-8\">\n<meta http-equiv=\"Content-Security-Policy\" content=\""
        let blocked: String = head + "default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid:\">\n</head><body></body>"
        let allowed: String =
            head + "default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid: https: http:\">\n</head><body>"
        XCTAssertFalse(ImageLifter.allowsRemoteImages(in: blocked))
        XCTAssertTrue(ImageLifter.allowsRemoteImages(in: allowed))
        XCTAssertFalse(ImageLifter.allowsRemoteImages(in: "<p>img-src https:</p>"), "no policy, no remote images")
        XCTAssertFalse(
            ImageLifter.allowsRemoteImages(
                in: blocked + "<meta http-equiv=\"Content-Security-Policy\" content=\"img-src https:\">"),
            "only the core's own policy, the first, counts")
    }

    /// An inline picture is loaded through the message's loader, never the network, and worked out once.
    func testInlinePictureIsLiftedWithoutTheNetworkAndCached() async throws {
        let fetches: CallCounter = CallCounter()
        let lifter: ImageLifter = ImageLifter(fetch: { _ in
            fetches.increment()
            return nil
        })
        let glyph: Data = try LiftFixtures.png(LiftFixtures.blackGlyph())
        let first: String? = await lifter.dataURL(for: "rimu-cid:logo", allowsRemote: false) { url in
            XCTAssertEqual(CIDURL.contentID(from: url), "logo")
            return InlineImage(mime: "image/png", data: glyph)
        }
        let lifted: String = try XCTUnwrap(first)
        XCTAssertTrue(lifted.hasPrefix("data:image/png;base64,"))
        let again: String? = await lifter.dataURL(for: "rimu-cid:other-name", allowsRemote: false) { _ in
            InlineImage(mime: "image/png", data: glyph)
        }
        XCTAssertEqual(again, lifted, "the same bytes give the cached result")
        let kept: Int = await lifter.count
        XCTAssertEqual(kept, 1)
        let missing: String? = await lifter.dataURL(for: "rimu-cid:gone", allowsRemote: true) { _ in nil }
        XCTAssertNil(missing)
        XCTAssertEqual(fetches.count, 0)
    }

    /// With remote content blocked no remote picture is fetched; with it
    /// allowed each address is fetched once, also when it is shown again.
    func testRemotePicturesAreFetchedOnlyWhenAllowedAndOnce() async throws {
        let fetches: CallCounter = CallCounter()
        let glyph: Data = try LiftFixtures.png(LiftFixtures.blackGlyph())
        let photo: Data = try LiftFixtures.png(LiftFixtures.pixels(size: 40) { _, _ in (90, 120, 60, 255) })
        let lifter: ImageLifter = ImageLifter(fetch: { url in
            fetches.increment()
            return url.lastPathComponent == "logo.png" ? glyph : photo
        })
        let inline: @Sendable (URL) async -> InlineImage? = { _ in
            XCTFail("a remote picture is not an inline one")
            return nil
        }

        for source in ["https://example.org/logo.png", "http://example.org/logo.png"] {
            let blocked: String? = await lifter.dataURL(for: source, allowsRemote: false, inline: inline)
            XCTAssertNil(blocked)
        }
        XCTAssertEqual(fetches.count, 0, "remote content is blocked: nothing is fetched")

        let first: String? = await lifter.dataURL(for: "https://example.org/logo.png", allowsRemote: true, inline: inline)
        XCTAssertEqual(first?.hasPrefix("data:image/png;base64,"), true)
        XCTAssertEqual(fetches.count, 1)
        let again: String? = await lifter.dataURL(for: "https://example.org/logo.png", allowsRemote: true, inline: inline)
        XCTAssertEqual(again, first)
        XCTAssertEqual(fetches.count, 1, "shown again: not fetched again")

        let unchanged: String? = await lifter.dataURL(for: "https://example.org/photo.png", allowsRemote: true, inline: inline)
        XCTAssertNil(unchanged, "nothing to lift")
        let unchangedAgain: String? = await lifter.dataURL(for: "https://example.org/photo.png", allowsRemote: true, inline: inline)
        XCTAssertNil(unchangedAgain)
        XCTAssertEqual(fetches.count, 2, "that verdict is remembered too")

        for source in ["file:///etc/hosts", "data:image/png;base64,AAAA", "ftp://example.org/logo.png", "not a url"] {
            let other: String? = await lifter.dataURL(for: source, allowsRemote: true, inline: inline)
            XCTAssertNil(other, source)
        }
        XCTAssertEqual(fetches.count, 2)
    }

    /// The cache drops the least recently used outcome beyond its limit.
    func testCacheKeepsTheMostRecentOutcomes() async throws {
        let lifter: ImageLifter = ImageLifter(limit: 2, fetch: { _ in nil })
        for shade: UInt8 in [0, 10, 20] {
            let glyph: [UInt8] = LiftFixtures.blackGlyph().enumerated().map { index, value in index % 4 == 3 ? value : shade }
            _ = await lifter.outcome(for: try LiftFixtures.png(glyph))
        }
        let kept: Int = await lifter.count
        XCTAssertEqual(kept, 2)
    }
}
