import AppKit
import XCTest

@testable import RimuUI

/// The width written after an inline image's reference, and the sizes the
/// menu offers.
final class InlineImageSizeTests: XCTestCase {
    /// A PNG of a given size.
    ///
    /// - Parameters:
    ///   - width: Pixels across.
    ///   - height: Pixels down.
    /// - Returns: The file's bytes.
    static func png(width: Int, height: Int = 10) throws -> Data {
        let rep: NSBitmapImageRep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// The menu's sizes, their widths and the pop-up's label.
    func testSizes() {
        XCTAssertEqual(InlineImageSize.allCases.map(\.title), ["Small", "Medium", "Large", "Best fit", "Original"])
        XCTAssertEqual(InlineImageSize.allCases.map(\.width), [240, 400, 640, .fit, nil])
        XCTAssertEqual(InlineImageSize.label(width: .fit), "Best fit")
        XCTAssertEqual(InlineImageSize.allCases.map { $0.caption(original: 1480) }, ["240 px", "400 px", "640 px", nil, "1480 px"])
        XCTAssertEqual(InlineImageSize.label(width: nil), "Original")
        XCTAssertEqual(InlineImageSize.label(width: 240), "Small")
        XCTAssertEqual(InlineImageSize.label(width: 300), "300 px", "a width typed by hand")
        XCTAssertNil(InlineImageSize.size(width: 300))
        for size in InlineImageSize.allCases {
            XCTAssertEqual(InlineImageSize.size(width: size.width), size)
        }
    }

    /// A written width is read with its reference and belongs to it.
    func testWidthIsReadAndIsPartOfTheReference() {
        let text: String = "a ![One](cid:1@rimu){width=240} b ![Two](cid:2@rimu) c"
        XCTAssertEqual(InlineImages.width(of: "1@rimu", in: text), 240)
        XCTAssertNil(InlineImages.width(of: "2@rimu", in: text))
        XCTAssertNil(InlineImages.width(of: "3@rimu", in: text))
        XCTAssertEqual(InlineImages.references(in: text), ["1@rimu", "2@rimu"])
        let ranges: [NSRange] = InlineImages.referenceRanges(in: text)
        XCTAssertEqual((text as NSString).substring(with: ranges[0]), "![One](cid:1@rimu){width=240}")
        XCTAssertEqual((text as NSString).substring(with: ranges[1]), "![Two](cid:2@rimu)")
        XCTAssertEqual(InlineImages.removingReferences(to: "1@rimu", in: text), "a  b ![Two](cid:2@rimu) c")
    }

    /// Only a whole number from 1 to 4096 right after the reference is a width.
    func testOnlyASaneNumberRightAfterTheReferenceIsAWidth() {
        for suffix in ["{width=0}", "{width=5000}", "{width=12px}", " {width=240}", "{width=240", "{width=}", "{width=٢٤٠}"] {
            let text: String = "![One](cid:1@rimu)" + suffix
            XCTAssertNil(InlineImages.width(of: "1@rimu", in: text), suffix)
            XCTAssertEqual(InlineImages.referenceRanges(in: text), [NSRange(location: 0, length: 18)], suffix)
        }
        XCTAssertEqual(InlineImages.width(of: "1@rimu", in: "![One](cid:1@rimu){width=4096}"), 4096)
        XCTAssertEqual(InlineImages.width(of: "1@rimu", in: "![One](cid:1@rimu){width=fit}"), .fit)
        XCTAssertNil(InlineImages.width(of: "1@rimu", in: "![One](cid:1@rimu){width=fits}"))
    }

    /// Setting a width writes, replaces or removes it on every reference to the image.
    func testSettingAWidth() {
        let text: String = "![One](cid:1@rimu) x ![One](cid:1@rimu){width=240} y ![Two](cid:2@rimu){width=400}"
        XCTAssertEqual(
            InlineImages.settingWidth(640, of: "1@rimu", in: text),
            "![One](cid:1@rimu){width=640} x ![One](cid:1@rimu){width=640} y ![Two](cid:2@rimu){width=400}")
        XCTAssertEqual(
            InlineImages.settingWidth(nil, of: "1@rimu", in: text),
            "![One](cid:1@rimu) x ![One](cid:1@rimu) y ![Two](cid:2@rimu){width=400}")
        XCTAssertEqual(InlineImages.settingWidth(240, of: "3@rimu", in: text), text)
        XCTAssertEqual(InlineImages.widthSuffix(240), "{width=240}")
        XCTAssertEqual(InlineImages.widthSuffix(nil), "")
        XCTAssertEqual(InlineImages.widthSuffix(.fit), "{width=fit}")
        XCTAssertEqual(
            InlineImages.settingWidth(.fit, of: "2@rimu", in: text),
            "![One](cid:1@rimu) x ![One](cid:1@rimu){width=240} y ![Two](cid:2@rimu){width=fit}")
        XCTAssertEqual(InlineImages.widthSuffix(0), "")
    }

    /// The pixel width comes from the image file.
    func testPixelWidth() throws {
        XCTAssertEqual(InlineImagePixels.width(of: try Self.png(width: 1480)), 1480)
        XCTAssertNil(InlineImagePixels.width(of: Data([0x89, 0x50, 0x4E, 0x47])))
        XCTAssertNil(InlineImagePixels.width(of: Data()))
    }

    /// The model knows an inline image's own width and written width, and
    /// each size request has a new id.
    @MainActor
    func testModel() throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        let model: ComposeModel = ComposeModel(
            draft: ComposeDraft(accountID: 1), accounts: try service.accounts(), initialFocus: .body, service: service,
            previewDebounce: .zero, autosaveDelay: .seconds(3600))
        let reference: String = try XCTUnwrap(
            model.addInlineImage(IncomingFile(filename: "Fjord.png", mime: "image/png", data: try Self.png(width: 1480))))
        let cid: String = try XCTUnwrap(model.draft.attachments.first?.inlineCid)
        XCTAssertEqual(model.inlineImageWidth(cid: cid), nil, "not in the text yet")
        XCTAssertEqual(InlineImages.width(of: cid, in: reference), .fit, "a new image starts at Best fit")
        model.setMarkdown(InlineImages.settingWidth(400, of: cid, in: reference))

        XCTAssertEqual(model.inlineImagePixelWidth(cid: cid), 1480)
        XCTAssertEqual(model.inlineImagePixelWidth(cid: cid), 1480, "kept")
        XCTAssertNil(model.inlineImagePixelWidth(cid: "other@rimu"))
        XCTAssertEqual(model.inlineImageWidth(cid: cid), 400)

        model.requestInlineImageWidth(240, cid: cid)
        XCTAssertEqual(model.imageSizeRequest, InlineImageSizeRequest(id: 1, cid: cid, width: 240))
        model.requestInlineImageWidth(nil, cid: cid)
        XCTAssertEqual(model.imageSizeRequest, InlineImageSizeRequest(id: 2, cid: cid, width: nil))
    }

    /// The chip's line names a pasted image as one; any other image by its type.
    func testThePastedImageIsNamedOnItsChip() throws {
        let data: Data = try Self.png(width: 300)
        let pasted: InlineImageToken = try XCTUnwrap(
            InlineImageToken.describing(
                ComposeAttachment(filename: InlineImages.pastedFilename, mime: "image/png", data: data, inlineCid: "1@rimu")))
        XCTAssertEqual(pasted.detail, "Pasted image · \(AttachmentFormatting.size(UInt64(data.count))) · sent inline")
        XCTAssertEqual(pasted.pixelWidth, 300)
        XCTAssertEqual(pasted.title(reference: "![Pasted image](cid:1@rimu){width=fit}", cid: "1@rimu"), "![Pasted image](Pasted image.png){width=fit}")
        let picked: InlineImageToken = try XCTUnwrap(
            InlineImageToken.describing(ComposeAttachment(filename: "Fjord.png", mime: "image/png", data: data, inlineCid: "2@rimu")))
        XCTAssertEqual(picked.detail, "PNG · \(AttachmentFormatting.size(UInt64(data.count))) · sent inline")
        XCTAssertNil(
            InlineImageToken.describing(ComposeAttachment(filename: "Fjord.png", mime: "image/png", data: Data([1, 2]), inlineCid: "3@rimu")))
    }
}
