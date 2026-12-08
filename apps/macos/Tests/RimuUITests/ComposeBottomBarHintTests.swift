import XCTest

@testable import RimuUI

/// The text line of the compose bottom bar: an error or notice when there is
/// one, else only when the draft was saved.
@MainActor
final class ComposeBottomBarHintTests: XCTestCase {
    /// With nothing to report and no save yet, the line is empty.
    func testNothingToSayShowsNothing() {
        let text: String = ComposeBottomBar.hintText(sendError: nil, saveError: nil, attachmentNotice: nil, savedText: nil)
        XCTAssertEqual(text, "")
    }

    /// After a save the line holds the saved text alone.
    func testSavedDraftShowsOnlyTheSavedText() {
        let text: String = ComposeBottomBar.hintText(sendError: nil, saveError: nil, attachmentNotice: nil, savedText: "Saved 14:02")
        XCTAssertEqual(text, "Saved 14:02")
    }

    /// A send error comes before a save error, a notice and the saved text.
    func testSendErrorComesFirst() {
        let text: String = ComposeBottomBar.hintText(
            sendError: "Add a recipient", saveError: "Couldn't save the draft", attachmentNotice: "Too large", savedText: "Saved 14:02")
        XCTAssertEqual(text, "Add a recipient")
    }

    /// A save error comes before an attachment notice and the saved text.
    func testSaveErrorComesBeforeNotice() {
        let text: String = ComposeBottomBar.hintText(
            sendError: nil, saveError: "Couldn't save the draft", attachmentNotice: "Too large", savedText: "Saved 14:02")
        XCTAssertEqual(text, "Couldn't save the draft")
    }

    /// An attachment notice comes before the saved text.
    func testAttachmentNoticeComesBeforeSavedText() {
        let text: String = ComposeBottomBar.hintText(sendError: nil, saveError: nil, attachmentNotice: "Too large", savedText: "Saved 14:02")
        XCTAssertEqual(text, "Too large")
    }
}
