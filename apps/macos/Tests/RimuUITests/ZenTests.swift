import RimuCore
import XCTest

@testable import RimuUI

/// What Zen shows besides the subject and the text: the original at the
/// bottom, a To line for a message to nobody yet, and the attachments.
@MainActor
final class ZenTests: XCTestCase {
    /// The quick reply fixture whose replies carry their original.
    ///
    /// - Parameter isEncrypted: Whether message 1 is encrypted.
    /// - Returns: The fake.
    private func makeService(isEncrypted: Bool = false) -> FakeMailService {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.setRepliesCarryOriginal(true)
        if isEncrypted {
            service.encryptionStore.setOpens(1)
        }
        return service
    }

    /// An answer to message 1 in a compose window.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - mode: How it is answered.
    ///   - editor: The chosen editor.
    /// - Returns: The window's model.
    private func answer(
        _ service: FakeMailService, _ mode: QuickReplyMode, in editor: ReplyEditor = .zen
    ) async throws -> ComposeModel {
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        model.general.replyEditor = editor
        await model.openQuickReply(mode, to: 1)
        return try XCTUnwrap(model.compose.models.values.first)
    }

    // MARK: The original

    /// The line starts closed with the card's caption, opens and closes, and
    /// is closed again the next time Zen opens.
    func testTheOriginalOpensAndCloses() async throws {
        let model: ComposeModel = try await answer(makeService(), .reply)
        XCTAssertNil(model.zenOriginal, "not rendered yet")
        await model.renderQuoted()
        let caption: String = try XCTUnwrap(model.quotedCaption)
        XCTAssertTrue(caption.hasPrefix("Original message"))
        XCTAssertEqual(model.zenOriginal, .closed(caption: caption))
        model.isZenOriginalOpen = true
        XCTAssertEqual(model.zenOriginal, .open)
        model.isZenOriginalOpen = false
        XCTAssertEqual(model.zenOriginal, .closed(caption: caption))
        model.isZenOriginalOpen = true
        model.toggleZen()
        model.toggleZen()
        XCTAssertEqual(model.zenOriginal, .closed(caption: caption))
    }

    /// Zen entered with ⌘. shows the same line, and a removed original none.
    func testZenEnteredLaterAndARemovedOriginal() async throws {
        let model: ComposeModel = try await answer(makeService(), .forward, in: .fullEditor)
        XCTAssertFalse(model.isZen)
        await model.renderQuoted()
        model.toggleZen()
        XCTAssertEqual(model.zenOriginal, .closed(caption: try XCTUnwrap(model.quotedCaption)))
        model.isZenOriginalOpen = true
        model.removeQuotedOriginal()
        XCTAssertNil(model.zenOriginal)
    }

    /// A new message has no line.
    func testANewMessageHasNoOriginal() async throws {
        let app: AppModel = await QuickReplyFixtures.makeModel(makeService())
        app.composeNew()
        let model: ComposeModel = try XCTUnwrap(app.compose.models.values.first)
        await model.renderQuoted()
        model.toggleZen()
        XCTAssertNil(model.zenOriginal)
    }

    /// An encrypted original that was left out says so; included, it has the
    /// line with the "not encrypted" caption.
    func testAnEncryptedOriginal() async throws {
        let model: ComposeModel = try await answer(makeService(isEncrypted: true), .reply)
        await model.renderQuoted()
        XCTAssertEqual(model.zenOriginal, .leftOut)
        await model.includeEncryptedOriginal()
        await model.renderQuoted()
        let caption: String = try XCTUnwrap(model.quotedCaption)
        XCTAssertTrue(caption.contains("not encrypted"), caption)
        XCTAssertEqual(model.zenOriginal, .closed(caption: caption))
        await model.removeEncryptedOriginal()
        XCTAssertEqual(model.zenOriginal, .leftOut)
    }

    /// The card takes at most half the view. In a low window it and the gap
    /// above the column shrink, and two lines of the text stay.
    func testTheCardsHeight() {
        let tall: ZenLayout = ZenLayout(height: 900, hasRecipientsLine: true, hasCard: true)
        XCTAssertEqual(tall.maxCardHeight, 450)
        XCTAssertEqual(tall.top, 98)
        XCTAssertEqual(ZenLayout(height: 368, hasRecipientsLine: true, hasCard: false).top, 98)
        // From the lowest window on, whose Zen view is 368 high.
        for height in stride(from: CGFloat(368), through: 900, by: 4) {
            for hasRecipientsLine in [true, false] {
                let layout: ZenLayout = ZenLayout(height: height, hasRecipientsLine: hasRecipientsLine, hasCard: true)
                let others: CGFloat = layout.top + (hasRecipientsLine ? 32 : 0) + 48 + 16 + 32 + 19 + 32
                XCTAssertGreaterThanOrEqual(height - others - layout.maxCardHeight, 60, "\(height)")
                XCTAssertGreaterThan(layout.maxCardHeight, ComposeForwardedOriginal.chromeHeight + 20, "\(height)")
            }
        }
    }

    /// The lowest window grows with the text size, so the open original shows
    /// some of the message at every size, under the To line too.
    func testTheOriginalInTheLowestWindow() {
        let size: TextSize = TextScale.shared.size
        defer { TextScale.shared.apply(size) }
        for size in TextSize.allCases {
            TextScale.shared.apply(size)
            // Under the title row.
            let height: CGFloat = ComposeWindow.minimumHeight - Metrics.scaled(52)
            let layout: ZenLayout = ZenLayout(height: height, hasRecipientsLine: true, hasCard: true)
            XCTAssertGreaterThanOrEqual(layout.maxCardHeight - ComposeForwardedOriginal.chromeHeight, 40, "\(size)")
        }
    }

    /// Leaving Zen, the cursor of a forward goes to its To field while that is empty, else to the text.
    func testTheCursorAfterZen() async throws {
        let model: ComposeModel = try await answer(makeService(), .forward)
        model.toggleZen()
        XCTAssertEqual(model.initialFocus, .to)
        model.toggleZen()
        model.setAddresses(.to, "anna@example.com, ")
        model.toggleZen()
        XCTAssertEqual(model.initialFocus, .body)
    }

    // MARK: Recipients

    /// A forward to nobody has a To line with the cursor; it stays when it is
    /// filled in, and is gone the next time Zen opens.
    func testAForwardHasAToLine() async throws {
        let model: ComposeModel = try await answer(makeService(), .forward)
        XCTAssertTrue(model.showsRecipientsInZen)
        XCTAssertTrue(model.zenStartsInRecipients)
        XCTAssertEqual(model.zenRecipients, "No recipients")
        model.setAddresses(.to, "anna@example.com, ")
        XCTAssertTrue(model.showsRecipientsInZen)
        model.toggleZen()
        XCTAssertFalse(model.showsRecipientsInZen)
        model.toggleZen()
        XCTAssertFalse(model.showsRecipientsInZen)
        XCTAssertFalse(model.zenStartsInRecipients)
    }

    /// A reply names its recipients in the footer only.
    func testAReplyHasNoToLine() async throws {
        let model: ComposeModel = try await answer(makeService(), .reply)
        XCTAssertFalse(model.showsRecipientsInZen)
        XCTAssertFalse(model.zenStartsInRecipients)
        XCTAssertTrue(model.zenRecipients.hasPrefix("To "), model.zenRecipients)
    }

    /// A new message to nobody has the line too, with the cursor in the text.
    func testANewMessageHasAToLine() async throws {
        let app: AppModel = await QuickReplyFixtures.makeModel(makeService())
        app.composeNew()
        let model: ComposeModel = try XCTUnwrap(app.compose.models.values.first)
        model.toggleZen()
        XCTAssertTrue(model.showsRecipientsInZen)
        XCTAssertFalse(model.zenStartsInRecipients)
    }

    /// The footer's recipients: a typed address counts once it is valid, and the rest are counted.
    func testTheFootersRecipients() async throws {
        let model: ComposeModel = try await answer(makeService(), .forward)
        model.setAddresses(.to, "ann")
        XCTAssertEqual(model.zenRecipients, "No recipients")
        model.setAddresses(.to, "ann@example.net")
        XCTAssertEqual(model.zenRecipients, "To ann@example.net")
        model.setAddresses(.to, "ann@example.net, bo@example.net, cy@example.net")
        XCTAssertEqual(model.zenRecipients, "To ann@example.net +2")
    }

    /// Nobody who gets the message is left out because of their field.
    func testTheFooterCountsCcAndBcc() async throws {
        let model: ComposeModel = try await answer(makeService(), .forward)
        XCTAssertEqual(model.zenRecipientList, "No recipients")
        model.setAddresses(.to, "ann@example.net, ")
        model.setAddresses(.cc, "carl@example.net")
        XCTAssertEqual(model.zenRecipients, "To ann@example.net +1")
        model.setAddresses(.bcc, "dee@example.net, eli@example.net, ")
        XCTAssertEqual(model.zenRecipients, "To ann@example.net +3")
        XCTAssertEqual(
            model.zenRecipientList, "To ann@example.net\nCc carl@example.net\nBcc dee@example.net, eli@example.net")
        model.setAddresses(.to, "")
        XCTAssertEqual(model.zenRecipients, "Cc carl@example.net +2")
        model.setAddresses(.cc, "")
        XCTAssertEqual(model.zenRecipients, "Bcc dee@example.net +1")
    }

    // MARK: Attachments

    /// Nothing, "1 attachment", "2 attachments".
    func testTheFootersAttachments() async throws {
        let model: ComposeModel = try await answer(makeService(), .reply)
        XCTAssertNil(model.zenAttachments)
        for (index, text) in ["1 attachment", "2 attachments"].enumerated() {
            model.attach([
                IncomingFile(filename: "\(index).txt", mime: "text/plain", data: Data("x".utf8))
            ])
            XCTAssertEqual(model.zenAttachments, text)
        }
    }

    /// The samples of a snapshot run are never saved, whatever their state.
    func testSnapshotSamplesAreNotSaved() async throws {
        for state in ZenSnapshotSample.State.allCases {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let app: AppModel = await QuickReplyFixtures.makeModel(service, autosaveDelay: .zero)
            await ZenSnapshotSample.show(state, in: app)
            let compose: ComposeModel = try XCTUnwrap(app.compose.models.values.first, state.rawValue)
            XCTAssertTrue(compose.isZen, state.rawValue)
            XCTAssertFalse(compose.isUntouched, state.rawValue)
            await compose.saveNow()
            await app.compose.closeWindow(compose)
            XCTAssertEqual(try service.drafts().count, 0, state.rawValue)
        }
    }
}
