import XCTest

@testable import RimuUI

/// The status at the right end of the compose title bar: an error or notice
/// when there is one, else only when the draft was saved.
@MainActor
final class ComposeTitleBarStatusTests: XCTestCase {
    /// With nothing to report and no save yet, the status is empty.
    func testNothingToSayShowsNothing() {
        let text: String = ComposeTitleBar.statusText(sendError: nil, saveError: nil, attachmentNotice: nil, savedText: nil)
        XCTAssertEqual(text, "")
    }

    /// After a save the status holds the saved text alone.
    func testSavedDraftShowsOnlyTheSavedText() {
        let text: String = ComposeTitleBar.statusText(sendError: nil, saveError: nil, attachmentNotice: nil, savedText: "Saved 14:02")
        XCTAssertEqual(text, "Saved 14:02")
    }

    /// A send error comes before a save error, a notice and the saved text.
    func testSendErrorComesFirst() {
        let text: String = ComposeTitleBar.statusText(
            sendError: "Add a recipient", saveError: "Couldn't save the draft", attachmentNotice: "Too large", savedText: "Saved 14:02")
        XCTAssertEqual(text, "Add a recipient")
    }

    /// A save error comes before an attachment notice and the saved text.
    func testSaveErrorComesBeforeNotice() {
        let text: String = ComposeTitleBar.statusText(
            sendError: nil, saveError: "Couldn't save the draft", attachmentNotice: "Too large", savedText: "Saved 14:02")
        XCTAssertEqual(text, "Couldn't save the draft")
    }

    /// An attachment notice comes before the saved text.
    func testAttachmentNoticeComesBeforeSavedText() {
        let text: String = ComposeTitleBar.statusText(sendError: nil, saveError: nil, attachmentNotice: "Too large", savedText: "Saved 14:02")
        XCTAssertEqual(text, "Too large")
    }
}
