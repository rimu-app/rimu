import AppKit
import RimuCore
import XCTest

@testable import RimuUI

/// "Reduce file size" in a draft: the per-image choice, the menus' lines,
/// the chips' texts, what is saved and what is sent.
@MainActor
final class ImageReductionComposeTests: XCTestCase {
    /// Shorthand for the test images.
    private typealias Images = ImageReductionTestImages

    /// A compose model over a fake core.
    ///
    /// - Parameter service: The fake core.
    /// - Returns: The model.
    private func makeCompose(_ service: FakeMailService = FakeMailService()) throws -> ComposeModel {
        service.addAccount(id: 1, email: "me@example.com")
        return ComposeModel(
            draft: ComposeDraft(accountID: 1, to: "anna@example.com", subject: "Photos"), accounts: try service.accounts(),
            initialFocus: .body, service: service, previewDebounce: .zero, autosaveDelay: .seconds(3600))
    }

    /// A size as the chips write it.
    ///
    /// - Parameter bytes: The size in bytes.
    /// - Returns: The text.
    private func size(_ bytes: Int) -> String {
        AttachmentFormatting.size(UInt64(bytes))
    }

    // MARK: The choice

    /// What the menus and chips read from a choice.
    func testWhatAChoiceSays() {
        let measuring: ImageReductionChoice = ImageReductionChoice(isChosen: true, originalBytes: 4000, measure: .measuring)
        XCTAssertTrue(measuring.isOn)
        XCTAssertTrue(measuring.canChoose)
        XCTAssertNil(measuring.reducedBytes)
        XCTAssertNil(measuring.sent, "nothing is claimed before the copy is made")
        XCTAssertNil(ImageReductionText.reducedSize(measuring), "no number rather than a guess")

        let reduced: ImageReductionChoice = ImageReductionChoice(
            isChosen: true, originalBytes: 4000, measure: .reduced(bytes: 1000, format: .jpeg))
        XCTAssertTrue(reduced.isOn)
        XCTAssertEqual(reduced.reducedBytes, 1000)
        XCTAssertEqual(reduced.sent?.bytes, 1000)
        XCTAssertEqual(ImageReductionText.reducedSize(reduced), size(1000))

        let off: ImageReductionChoice = ImageReductionChoice(
            isChosen: false, originalBytes: 4000, measure: .reduced(bytes: 1000, format: .jpeg))
        XCTAssertFalse(off.isOn)
        XCTAssertNil(off.sent)
        XCTAssertEqual(ImageReductionText.reducedSize(off), size(1000), "the menu says what reducing would give")

        let useless: ImageReductionChoice = ImageReductionChoice(isChosen: true, originalBytes: 4000, measure: .noSaving)
        XCTAssertFalse(useless.isOn, "the original is sent")
        XCTAssertFalse(useless.canChoose)
        XCTAssertNil(useless.sent)
        XCTAssertEqual(ImageReductionText.reducedSize(useless), size(4000), "no saving: the file's own size")
    }

    // MARK: Menus

    /// The image size menu ends with a hairline and "Reduce file size".
    func testTheImageSizeMenuHasTheReduceLine() {
        XCTAssertEqual(ImageSizeMenu.width, 224)
        let off: ImageReductionChoice = ImageReductionChoice(
            isChosen: false, originalBytes: 1_800_000, measure: .reduced(bytes: 420_000, format: .png))
        let rows: [TextMenuRow] = ImageSizeMenu.rows(current: .fit, original: 2960, reduction: off)
        XCTAssertEqual(rows.map(\.title), ["Small", "Medium", "Large", "Best fit", "Original", "", "Reduce file size"])
        XCTAssertEqual(rows.map(\.kind), [.item, .item, .item, .item, .item, .separator, .item])
        XCTAssertEqual(rows.map(\.trailing), ["240 px", "400 px", "640 px", nil, "2960 px", nil, size(420_000)])
        XCTAssertEqual(rows.map(\.checked), [false, false, false, true, false, nil, false])
        XCTAssertTrue(rows[5].spansWidth, "the hairline runs the whole width")
        XCTAssertEqual(rows[6].id, ImageSizeMenu.reduceID)
        XCTAssertTrue(rows[6].isEnabled)
        // The card is as high as the mock's (187): six lines, the hairline, the padding.
        XCTAssertEqual(TextMenuCard.height(of: rows), 6 * TextMenuCard.rowHeight + 9 + 10)

        let on: ImageReductionChoice = ImageReductionChoice(
            isChosen: true, originalBytes: 1_800_000, measure: .reduced(bytes: 420_000, format: .png))
        XCTAssertEqual(ImageSizeMenu.rows(current: .fit, original: 2960, reduction: on).last?.checked, true)

        let measuring: ImageReductionChoice = ImageReductionChoice(isChosen: false, originalBytes: 1_800_000, measure: .measuring)
        let pending: TextMenuRow? = ImageSizeMenu.rows(current: nil, original: 2960, reduction: measuring).last
        XCTAssertNil(pending?.trailing)
        XCTAssertEqual(pending?.isEnabled, true)

        let useless: ImageReductionChoice = ImageReductionChoice(isChosen: true, originalBytes: 1_800_000, measure: .noSaving)
        let quiet: TextMenuRow? = ImageSizeMenu.rows(current: nil, original: 2960, reduction: useless).last
        XCTAssertEqual(quiet?.isEnabled, false)
        XCTAssertEqual(quiet?.isChoosable, false)
        XCTAssertEqual(quiet?.checked, false)
        XCTAssertEqual(quiet?.trailing, size(1_800_000))

        XCTAssertEqual(
            ImageSizeMenu.rows(current: .fit, original: 2960, reduction: nil).map(\.title),
            ["Small", "Medium", "Large", "Best fit", "Original"], "an image that cannot be reduced has only the sizes")
    }

    /// The file size menu of an attached image has "Original" and "Reduced".
    func testTheFileSizeMenu() {
        let off: ImageReductionChoice = ImageReductionChoice(
            isChosen: false, originalBytes: 4_200_000, measure: .reduced(bytes: 610_000, format: .jpeg))
        XCTAssertEqual(ImageFileSizeMenu.label(off), "Original")
        let rows: [TextMenuRow] = ImageFileSizeMenu.rows(off)
        XCTAssertEqual(rows.map(\.title), ["Original", "Reduced"])
        XCTAssertEqual(rows.map(\.trailing), [size(4_200_000), size(610_000)])
        XCTAssertEqual(rows.map(\.checked), [true, false])
        XCTAssertEqual(ImageFileSizeMenu.width, 224)
        XCTAssertEqual(ImageReductionText.fileSize, "File size")

        let on: ImageReductionChoice = ImageReductionChoice(
            isChosen: true, originalBytes: 4_200_000, measure: .reduced(bytes: 610_000, format: .jpeg))
        XCTAssertEqual(ImageFileSizeMenu.label(on), "Reduced")
        XCTAssertEqual(ImageFileSizeMenu.rows(on).map(\.checked), [false, true])

        let useless: ImageReductionChoice = ImageReductionChoice(isChosen: true, originalBytes: 4_200_000, measure: .noSaving)
        XCTAssertEqual(ImageFileSizeMenu.label(useless), "Original")
        XCTAssertEqual(ImageFileSizeMenu.rows(useless).map(\.checked), [true, false])
        XCTAssertEqual(ImageFileSizeMenu.rows(useless).map(\.isEnabled), [true, false])
    }

    /// The menu passes over a line that cannot be chosen.
    func testALineThatCannotBeChosenIsPassedOver() {
        let row: TextMenuRow = .choice("a", "A", checked: false, isEnabled: false)
        XCTAssertFalse(row.isChoosable)
        XCTAssertTrue(TextMenuRow.choice("a", "A", checked: false).isChoosable)
        XCTAssertFalse(TextMenuRow.separator("s").isChoosable)
        XCTAssertFalse(TextMenuRow.separator("s").spansWidth)
        XCTAssertFalse(TextMenuRow.note("n", "N").isChoosable)
    }

    // MARK: Chip texts

    /// The attachment chip says what is sent, and what the file was.
    func testTheChipMeta() {
        let png: ComposeAttachment = ComposeAttachment(
            filename: "hours-w47.png", mime: "image/png", data: Data(count: 1_800_000), inlineCid: "1@rimu")
        let reduced: ImageReductionChoice = ImageReductionChoice(
            isChosen: true, originalBytes: 1_800_000, measure: .reduced(bytes: 420_000, format: .png))
        XCTAssertEqual(
            ImageReductionText.chipMeta(of: png, reduction: reduced, inline: true),
            "PNG · \(size(420_000)), was \(size(1_800_000)) · shown in the text")
        XCTAssertEqual(
            ImageReductionText.chipMeta(of: png, reduction: reduced, inline: false), "PNG · \(size(420_000)), was \(size(1_800_000))")
        let off: ImageReductionChoice = ImageReductionChoice(
            isChosen: false, originalBytes: 1_800_000, measure: .reduced(bytes: 420_000, format: .png))
        XCTAssertEqual(ImageReductionText.chipMeta(of: png, reduction: off, inline: true), "PNG · \(size(1_800_000)) · shown in the text")
        XCTAssertEqual(ImageReductionText.chipMeta(of: png, reduction: nil, inline: false), "PNG · \(size(1_800_000))")
        let measuring: ImageReductionChoice = ImageReductionChoice(isChosen: true, originalBytes: 1_800_000, measure: .measuring)
        XCTAssertEqual(ImageReductionText.chipMeta(of: png, reduction: measuring, inline: false), "PNG · \(size(1_800_000))")
        let useless: ImageReductionChoice = ImageReductionChoice(isChosen: true, originalBytes: 1_800_000, measure: .noSaving)
        XCTAssertEqual(ImageReductionText.chipMeta(of: png, reduction: useless, inline: false), "PNG · \(size(1_800_000))")

        // A photo whose type changes is named by the type that is sent.
        let heic: ComposeAttachment = ComposeAttachment(filename: "IMG_2041.heic", mime: "image/heic", data: Data(count: 4_200_000))
        let photo: ImageReductionChoice = ImageReductionChoice(
            isChosen: true, originalBytes: 4_200_000, measure: .reduced(bytes: 610_000, format: .jpeg))
        XCTAssertEqual(
            ImageReductionText.chipMeta(of: heic, reduction: photo, inline: false), "JPG · \(size(610_000)), was \(size(4_200_000))")
        XCTAssertEqual(
            ImageReductionText.sentFile(of: heic, reduction: photo),
            ImageReductionText.SentFile(filename: "IMG_2041.jpg", mime: "image/jpeg", bytes: 610_000))
    }

    /// The chip in the text gives the size that is sent.
    func testTheChipInTheTextGivesTheSentSize() throws {
        let compose: ComposeModel = try makeCompose()
        let data: Data = try Images.photo(width: 1600, height: 1200)
        let reference: String = try XCTUnwrap(
            compose.addInlineImage(IncomingFile(filename: InlineImages.pastedFilename, mime: "image/png", data: data)))
        compose.setMarkdown(reference)
        let cid: String = try XCTUnwrap(compose.draft.attachments.first?.inlineCid)
        XCTAssertEqual(compose.inlineImageChip(cid: cid)?.detail, "Pasted image · \(size(data.count)) · sent inline")
        XCTAssertEqual(compose.inlineImageChip(cid: cid)?.reduction?.isChosen, false)
        XCTAssertNil(compose.inlineImageToken(cid: cid)?.reduction, "the kept description has no choice")
    }

    // MARK: The model

    /// A new image is not reduced; choosing the line reduces it, measures
    /// the copy off the main thread and counts it in what is sent.
    func testChoosingReducesAndMeasures() async throws {
        let compose: ComposeModel = try makeCompose()
        let data: Data = try Images.photo(width: 2400, height: 1800)
        let reference: String = try XCTUnwrap(compose.addInlineImage(IncomingFile(filename: "Fjord.jpg", mime: "image/jpeg", data: data)))
        compose.setMarkdown(reference)
        let attachment: ComposeAttachment = try XCTUnwrap(compose.draft.attachments.first)
        let cid: String = try XCTUnwrap(attachment.inlineCid)
        XCTAssertFalse(attachment.reducesFileSize, "off for every new image")
        XCTAssertEqual(compose.imageReductionLimit(for: attachment), .longSide(2000), "Best fit")

        let first: ImageReductionChoice = try XCTUnwrap(compose.imageReductionChoice(for: attachment))
        XCTAssertEqual(first, ImageReductionChoice(isChosen: false, originalBytes: data.count, measure: .measuring))
        await compose.imageReductionsSettled()
        let measured: ImageReductionChoice = try XCTUnwrap(compose.imageReductionChoice(for: attachment))
        let bytes: Int = try XCTUnwrap(measured.reducedBytes)
        XCTAssertLessThan(bytes, data.count)
        XCTAssertFalse(measured.isOn)
        XCTAssertEqual(compose.attachmentSendBytes, data.count, "not chosen: the file itself counts")

        let revision: Int = compose.imageReductionRevision
        compose.toggleReducesFileSize(cid: cid)
        XCTAssertTrue(compose.draft.attachments[0].reducesFileSize)
        XCTAssertGreaterThan(compose.imageReductionRevision, revision, "the editor's chips follow")
        XCTAssertEqual(compose.attachmentSendBytes, bytes)
        XCTAssertEqual(compose.draft.attachments[0].data, data, "the draft keeps the original")
        XCTAssertEqual(compose.inlineImageChip(cid: cid)?.detail, "JPG · \(size(bytes)) · sent inline")
        XCTAssertEqual(
            ImageReductionText.chipMeta(
                of: compose.draft.attachments[0], reduction: compose.imageReductionChoice(for: compose.draft.attachments[0]),
                inline: true),
            "JPG · \(size(bytes)), was \(size(data.count)) · shown in the text")

        compose.toggleReducesFileSize(cid: cid)
        XCTAssertFalse(compose.draft.attachments[0].reducesFileSize)
        XCTAssertEqual(compose.attachmentSendBytes, data.count)
    }

    /// Changing the shown size measures the copy again for the new width.
    func testChangingTheShownSizeMeasuresAgain() async throws {
        let compose: ComposeModel = try makeCompose()
        let data: Data = try Images.photo(width: 2400, height: 1800)
        let reference: String = try XCTUnwrap(compose.addInlineImage(IncomingFile(filename: "Fjord.jpg", mime: "image/jpeg", data: data)))
        compose.setMarkdown(reference)
        let attachment: ComposeAttachment = try XCTUnwrap(compose.draft.attachments.first)
        let cid: String = try XCTUnwrap(attachment.inlineCid)
        compose.toggleReducesFileSize(cid: cid)
        _ = compose.imageReductionChoice(for: attachment)
        await compose.imageReductionsSettled()
        let atFit: Int = try XCTUnwrap(compose.imageReductionChoice(for: attachment)?.reducedBytes)

        compose.setMarkdown(InlineImages.settingWidth(InlineImageSize.small.width, of: cid, in: reference))
        XCTAssertEqual(compose.imageReductionLimit(for: attachment), .width(480))
        XCTAssertEqual(compose.imageReductionChoice(for: attachment)?.measure, .measuring, "not known for the new width yet")
        XCTAssertEqual(compose.attachmentSendBytes, data.count, "nothing is assumed meanwhile")
        await compose.imageReductionsSettled()
        let atSmall: Int = try XCTUnwrap(compose.imageReductionChoice(for: attachment)?.reducedBytes)
        XCTAssertLessThan(atSmall, atFit)
        XCTAssertEqual(compose.attachmentSendBytes, atSmall)

        // Back at Best fit the copy made before is used again.
        compose.setMarkdown(reference)
        XCTAssertEqual(compose.imageReductionChoice(for: attachment)?.reducedBytes, atFit)

        // Taken out of the text it is an attached image.
        compose.setMarkdown("No picture")
        XCTAssertEqual(compose.imageReductionLimit(for: attachment), .attached)
    }

    /// Files that cannot be reduced have no choice, whatever the draft says.
    func testFilesThatCannotBeReducedHaveNoChoice() async throws {
        let compose: ComposeModel = try makeCompose()
        compose.attach([
            IncomingFile(filename: "timesheet.pdf", mime: "application/pdf", data: Data("%PDF-1.4".utf8)),
            IncomingFile(filename: "spin.gif", mime: "image/gif", data: try Images.animatedGIF()),
            IncomingFile(filename: "logo.svg", mime: "image/svg+xml", data: Data("<svg/>".utf8)),
            // An image by its bytes, but not said to be one.
            IncomingFile(filename: "raw.bin", mime: "application/octet-stream", data: try Images.photo(width: 400, height: 300)),
        ])
        for attachment in compose.draft.attachments {
            XCTAssertNil(compose.imageReductionChoice(for: attachment), attachment.filename)
            compose.setReducesFileSize(true, attachment: attachment.id)
        }
        let sent: [DraftFile] = await compose.sendingFiles()
        XCTAssertEqual(sent.map(\.data), compose.draft.attachments.map(\.data), "sent byte for byte")
        XCTAssertTrue(sent.allSatisfy { $0.original == nil })
        XCTAssertEqual(sent.map(\.filename), ["timesheet.pdf", "spin.gif", "logo.svg", "raw.bin"])
    }

    /// Reducing can take a draft back under the size warning.
    func testReducingCanClearTheSizeWarning() async throws {
        let compose: ComposeModel = try makeCompose()
        let photo: Data = try Images.photo(width: 2600, height: 1950)
        XCTAssertTrue(compose.attach([IncomingFile(filename: "IMG_1.jpg", mime: "image/jpeg", data: photo)]))
        let filler: Data = Data(count: ComposeModel.warnBytes - photo.count + 1000)
        XCTAssertTrue(compose.attach([IncomingFile(filename: "video.mov", mime: "video/quicktime", data: filler)]))
        XCTAssertTrue(compose.attachmentNotice?.hasPrefix("Large message") ?? false)

        let image: ComposeAttachment = compose.draft.attachments[0]
        compose.setReducesFileSize(true, attachment: image.id)
        _ = compose.imageReductionChoice(for: image)
        await compose.imageReductionsSettled()
        XCTAssertLessThanOrEqual(compose.attachmentSendBytes, ComposeModel.warnBytes)
        XCTAssertNil(compose.attachmentNotice, "the reduced copy is what counts")

        compose.setReducesFileSize(false, attachment: image.id)
        XCTAssertTrue(compose.attachmentNotice?.hasPrefix("Large message") ?? false)
    }

    /// A note about something else is not wiped when a copy is measured.
    func testAnotherNoteIsLeftAlone() async throws {
        let compose: ComposeModel = try makeCompose()
        compose.attach([IncomingFile(filename: "IMG_1.jpg", mime: "image/jpeg", data: try Images.photo(width: 800, height: 600))])
        compose.attachmentNotice = "Could not read the file: gone"
        _ = compose.imageReductionChoice(for: compose.draft.attachments[0])
        await compose.imageReductionsSettled()
        XCTAssertEqual(compose.attachmentNotice, "Could not read the file: gone")
    }

    // MARK: Saved and sent

    /// The choice is saved with the draft, with the original file, and comes back.
    func testTheChoiceIsSavedWithTheDraft() async throws {
        let service: FakeMailService = FakeMailService()
        let compose: ComposeModel = try makeCompose(service)
        let photo: Data = try Images.photo(width: 2400, height: 1800)
        compose.attach([
            IncomingFile(filename: "IMG_1.jpg", mime: "image/jpeg", data: photo),
            IncomingFile(filename: "IMG_2.jpg", mime: "image/jpeg", data: photo),
        ])
        compose.setReducesFileSize(true, attachment: compose.draft.attachments[1].id)
        XCTAssertEqual(compose.info().attachments.map(\.reduceFileSize), [false, true])
        XCTAssertEqual(compose.info().attachments.map(\.data), [photo, photo], "the draft holds the original bytes")

        await compose.saveNow(force: true)
        let saved: DraftInfo = try XCTUnwrap(compose.savedDraftID.flatMap(service.savedDraft))
        XCTAssertEqual(saved.attachments.map(\.reduceFileSize), [false, true])
        XCTAssertEqual(saved.attachments.map(\.data), [photo, photo])
        let reopened: ComposeDraft = ComposeDraft(info: saved)
        XCTAssertEqual(reopened.attachments.map(\.reducesFileSize), [false, true])
        XCTAssertEqual(reopened.info().attachments.map(\.reduceFileSize), [false, true], "and is saved again")
    }

    /// Sending puts the smaller copy in the message, under the new type's
    /// name; an image left at Original goes out byte for byte.
    func testSendingSendsTheSmallerCopy() async throws {
        let service: FakeMailService = FakeMailService()
        let compose: ComposeModel = try makeCompose(service)
        let scan: Data = try Images.file(try Images.picture(width: 2400, height: 1800), as: .tiff)
        let photo: Data = try Images.photo(width: 2400, height: 1800)
        compose.attach([
            IncomingFile(filename: "scan.tiff", mime: "image/tiff", data: scan),
            IncomingFile(filename: "IMG_2.jpg", mime: "image/jpeg", data: photo),
        ])
        let reference: String = try XCTUnwrap(compose.addInlineImage(IncomingFile(filename: "Fjord.jpg", mime: "image/jpeg", data: photo)))
        let cid: String = try XCTUnwrap(compose.draft.attachments.last?.inlineCid)
        compose.setMarkdown("Look:\n\n" + InlineImages.settingWidth(InlineImageSize.small.width, of: cid, in: reference))
        compose.setReducesFileSize(true, attachment: compose.draft.attachments[0].id)
        compose.toggleReducesFileSize(cid: cid)

        // Nothing was measured yet: Send makes the copies itself.
        let outbox: Int64? = await compose.send()
        XCTAssertNotNil(outbox)
        let sent: [DraftFile] = try XCTUnwrap(service.sentDrafts.last).attachments
        XCTAssertEqual(sent.map(\.filename), ["scan.jpg", "IMG_2.jpg", "Fjord.jpg"])
        XCTAssertEqual(sent.map(\.mime), ["image/jpeg", "image/jpeg", "image/jpeg"])
        XCTAssertEqual(sent.map(\.inlineCid), [nil, nil, cid])
        XCTAssertEqual(sent.map(\.original), [
            OriginalFile(filename: "scan.tiff", mime: "image/tiff", data: scan), nil,
            OriginalFile(filename: "Fjord.jpg", mime: "image/jpeg", data: photo),
        ], "the core keeps what was attached until the message was sent")
        XCTAssertEqual(sent[1].data, photo, "left at Original: byte for byte")
        XCTAssertLessThan(sent[0].data.count, scan.count)
        XCTAssertEqual(try Images.type(of: sent[0].data), .jpeg)
        XCTAssertEqual([try Images.decoded(sent[0].data).width, try Images.decoded(sent[0].data).height], [2000, 1500])
        XCTAssertLessThan(sent[2].data.count, photo.count)
        XCTAssertEqual(try Images.decoded(sent[2].data).width, 480, "twice the shown width")
        let taken: DraftInfo = try XCTUnwrap(service.outgoingToDraft(outboxId: try XCTUnwrap(outbox))).draft
        XCTAssertEqual(taken.attachments.map(\.data), [scan, photo, photo], "and gives it back with the draft")
        XCTAssertEqual(taken.attachments.map(\.reduceFileSize), [true, false, true])
        XCTAssertEqual(compose.draft.attachments.map(\.data), [scan, photo, photo], "the draft still holds the originals")
    }

    /// A copy that would not be smaller is not sent: the original is.
    func testACopyThatSavesNothingIsNotSent() async throws {
        let compose: ComposeModel = try makeCompose()
        let small: Data = try Images.file(
            try Images.picture(width: 200, height: 150), as: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.2])
        compose.attach([IncomingFile(filename: "thumb.jpg", mime: "image/jpeg", data: small)])
        let attachment: ComposeAttachment = compose.draft.attachments[0]
        compose.setReducesFileSize(true, attachment: attachment.id)
        let sent: [DraftFile] = await compose.sendingFiles()
        XCTAssertEqual(sent.first?.data, small)
        XCTAssertEqual(sent.first?.filename, "thumb.jpg")
        XCTAssertEqual(sent.map(\.original), [nil], "the message has it")
        let choice: ImageReductionChoice = try XCTUnwrap(compose.imageReductionChoice(for: attachment))
        XCTAssertEqual(choice.measure, .noSaving)
        XCTAssertFalse(choice.isOn)
        XCTAssertEqual(compose.attachmentSendBytes, small.count)
        XCTAssertEqual(ImageReductionText.chipMeta(of: attachment, reduction: choice, inline: false), "JPG · \(size(small.count))")
    }

    // MARK: The default for new images

    /// With the preference on, every new image starts reduced; other files
    /// and images already in the draft are left as they are.
    func testThePreferenceDecidesANewImagesChoice() throws {
        let compose: ComposeModel = try makeCompose()
        let photo: Data = try Images.photo(width: 800, height: 600)
        compose.attach([IncomingFile(filename: "before.jpg", mime: "image/jpeg", data: photo)])
        var on: Bool = true
        compose.reducesNewImages = { on }
        compose.attach([
            IncomingFile(filename: "attached.jpg", mime: "image/jpeg", data: photo),
            IncomingFile(filename: "timesheet.pdf", mime: "application/pdf", data: Data("%PDF-1.4".utf8)),
            IncomingFile(filename: "spin.gif", mime: "image/gif", data: try Images.animatedGIF()),
        ])
        XCTAssertNotNil(compose.addInlineImage(IncomingFile(filename: InlineImages.pastedFilename, mime: "image/png", data: photo)))
        XCTAssertEqual(compose.draft.attachments.map(\.reducesFileSize), [false, true, false, false, true])
        on = false
        compose.attach([IncomingFile(filename: "after.jpg", mime: "image/jpeg", data: photo)])
        XCTAssertEqual(compose.draft.attachments.last?.reducesFileSize, false)
        compose.setReducesFileSize(false, attachment: compose.draft.attachments[1].id)
        XCTAssertFalse(compose.draft.attachments[1].reducesFileSize, "the choice per image still wins")
    }

    /// The preference is off by default and is kept.
    func testThePreferenceDefaultsOffAndIsKept() {
        let store: MemoryPreferences = MemoryPreferences()
        let settings: GeneralSettings = GeneralSettings(store: store)
        XCTAssertFalse(settings.reducesNewImages)
        settings.reducesNewImages = true
        XCTAssertEqual(store.object(forKey: "general.reducesNewImages") as? Bool, true)
        XCTAssertTrue(GeneralSettings(store: store).reducesNewImages)
    }
}
