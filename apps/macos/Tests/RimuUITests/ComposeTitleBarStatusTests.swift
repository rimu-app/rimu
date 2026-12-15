import XCTest

@testable import RimuUI

/// Where the compose window says what: the neutral status at the right end
/// of the title bar, a send or save error in the bottom bar (in Zen, which
/// has no bottom bar, in the title bar).
@MainActor
final class ComposeTitleBarStatusTests: XCTestCase {
    /// With nothing to report and no save yet, the status is empty.
    func testNothingToSayShowsNothing() {
        let text: String = ComposeTitleBar.statusText(
            sendError: nil, saveError: nil, attachmentNotice: nil, savedText: nil, isZen: false)
        XCTAssertEqual(text, "")
        XCTAssertNil(ComposeBottomBar.errorText(sendError: nil, saveError: nil))
    }

    /// After a save the status holds the saved text alone.
    func testSavedDraftShowsOnlyTheSavedText() {
        let text: String = ComposeTitleBar.statusText(
            sendError: nil, saveError: nil, attachmentNotice: nil, savedText: "Saved 14:02", isZen: false)
        XCTAssertEqual(text, "Saved 14:02")
    }

    /// An attachment notice comes before the saved text.
    func testAttachmentNoticeComesBeforeSavedText() {
        let text: String = ComposeTitleBar.statusText(
            sendError: nil, saveError: nil, attachmentNotice: "Too large", savedText: "Saved 14:02", isZen: false)
        XCTAssertEqual(text, "Too large")
    }

    /// An error leaves the title bar's status as it is: both can show.
    func testErrorsDoNotTakeTheStatusPlace() {
        let saved: String = ComposeTitleBar.statusText(
            sendError: "Add a recipient", saveError: "Couldn't save the draft", attachmentNotice: nil, savedText: "Saved 14:02",
            isZen: false)
        XCTAssertEqual(saved, "Saved 14:02")
        let notice: String = ComposeTitleBar.statusText(
            sendError: "Add a recipient", saveError: nil, attachmentNotice: "Too large", savedText: "Saved 14:02", isZen: false)
        XCTAssertEqual(notice, "Too large")
        let nothing: String = ComposeTitleBar.statusText(
            sendError: "Add a recipient", saveError: nil, attachmentNotice: nil, savedText: nil, isZen: false)
        XCTAssertEqual(nothing, "")
    }

    /// The bottom bar shows the send error before a save error.
    func testBottomBarShowsTheSendErrorFirst() {
        XCTAssertEqual(
            ComposeBottomBar.errorText(sendError: "Add a recipient", saveError: "Couldn't save the draft"), "Add a recipient")
    }

    /// The bottom bar shows a save error when sending did not fail.
    func testBottomBarShowsTheSaveError() {
        XCTAssertEqual(ComposeBottomBar.errorText(sendError: nil, saveError: "Couldn't save the draft"), "Couldn't save the draft")
    }

    /// Zen has no bottom bar: an error comes first in the title bar there.
    func testZenShowsErrorsInTheTitleBar() {
        let send: String = ComposeTitleBar.statusText(
            sendError: "Add a recipient", saveError: "Couldn't save the draft", attachmentNotice: "Too large",
            savedText: "Saved 14:02", isZen: true)
        XCTAssertEqual(send, "Add a recipient")
        let save: String = ComposeTitleBar.statusText(
            sendError: nil, saveError: "Couldn't save the draft", attachmentNotice: "Too large", savedText: "Saved 14:02", isZen: true)
        XCTAssertEqual(save, "Couldn't save the draft")
        let saved: String = ComposeTitleBar.statusText(
            sendError: nil, saveError: nil, attachmentNotice: nil, savedText: "Saved 14:02", isZen: true)
        XCTAssertEqual(saved, "Saved 14:02")
    }
}
