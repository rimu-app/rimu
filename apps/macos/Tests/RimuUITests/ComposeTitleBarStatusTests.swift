import XCTest

@testable import RimuUI

/// Where the compose window says what: the neutral status at the right end
/// of the title bar, a send or save error in the bottom bar (in Zen, which
/// has no bottom bar, in the title bar).
@MainActor
final class ComposeTitleBarStatusTests: XCTestCase {
    /// With nothing to report and no save yet, the status is empty.
    func testNothingToSayShowsNothing() {
        let text: ComposeStatus = ComposeStatus(
            sendError: nil, saveError: nil, attachmentNotice: nil, savedText: nil, isZen: false)
        XCTAssertEqual(text.text, "")
        XCTAssertNil(ComposeBottomBar.errorText(sendError: nil, saveError: nil))
    }

    /// After a save the status holds the saved text alone.
    func testSavedDraftShowsOnlyTheSavedText() {
        let text: ComposeStatus = ComposeStatus(
            sendError: nil, saveError: nil, attachmentNotice: nil, savedText: "Saved 14:02", isZen: false)
        XCTAssertEqual(text.text, "Saved 14:02")
    }

    /// An attachment notice comes before the saved text.
    func testAttachmentNoticeComesBeforeSavedText() {
        let text: ComposeStatus = ComposeStatus(
            sendError: nil, saveError: nil, attachmentNotice: "Too large", savedText: "Saved 14:02", isZen: false)
        XCTAssertEqual(text.text, "Too large")
    }

    /// An error that the bottom bar shows leaves the title bar's status as it is.
    func testErrorsDoNotTakeTheStatusPlace() {
        for (sendError, saveError) in [("Add a recipient", nil), (nil, "Couldn't save the draft")] as [(String?, String?)] {
            let saved: ComposeStatus = ComposeStatus(
                sendError: sendError, saveError: saveError, attachmentNotice: nil, savedText: "Saved 14:02", isZen: false)
            XCTAssertEqual(saved.text, "Saved 14:02")
            XCTAssertEqual(saved.tooltip, "")
            let notice: ComposeStatus = ComposeStatus(
                sendError: sendError, saveError: saveError, attachmentNotice: "Too large", savedText: "Saved 14:02",
                isZen: false)
            XCTAssertEqual(notice.text, "Too large")
            let nothing: ComposeStatus = ComposeStatus(
                sendError: sendError, saveError: saveError, attachmentNotice: nil, savedText: nil, isZen: false)
            XCTAssertEqual(nothing.text, "")
        }
    }

    /// Whatever went wrong shows in one of the two bars, in Zen in the title
    /// bar, and all of it is in a tooltip there.
    func testNoErrorHidesAnother() {
        for isZen in [false, true] {
            for sendError in [nil, "Add a recipient."] {
                for saveError in [nil, "Couldn't save the draft"] {
                    for notice in [nil, "Could not read a.txt.", "Could not read a.txt.\nCould not read b.txt."] {
                        let status: ComposeStatus = ComposeStatus(
                            sendError: sendError, saveError: saveError, attachmentNotice: notice, savedText: "Saved 14:02",
                            isZen: isZen)
                        let bottom: String = isZen
                            ? "" : ComposeBottomBar.errorText(sendError: sendError, saveError: saveError) ?? ""
                        for wrong in [sendError, saveError, notice].compactMap({ $0 }) {
                            XCTAssertTrue(
                                status.tooltip.contains(wrong) || bottom.contains(wrong),
                                "\(wrong), Zen: \(isZen), in \(status.lines) and \(bottom)")
                        }
                        XCTAssertLessThanOrEqual(status.lines.count, 2)
                    }
                }
            }
        }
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
        let send: ComposeStatus = ComposeStatus(
            sendError: "Add a recipient.", saveError: "Couldn't save the draft", attachmentNotice: "Too large",
            savedText: "Saved 14:02", isZen: true)
        XCTAssertEqual(send.text, "Add a recipient. Couldn't save the draft\nToo large")
        XCTAssertEqual(send.lines.map(\.kind), [.error, .notice])
        let save: ComposeStatus = ComposeStatus(
            sendError: nil, saveError: "Couldn't save the draft", attachmentNotice: "Too large", savedText: "Saved 14:02", isZen: true)
        XCTAssertEqual(save.text, "Couldn't save the draft\nToo large")
        let saved: ComposeStatus = ComposeStatus(
            sendError: nil, saveError: nil, attachmentNotice: nil, savedText: "Saved 14:02", isZen: true)
        XCTAssertEqual(saved.text, "Saved 14:02")
        let held: ComposeStatus = ComposeStatus(
            sendError: "Could not read a.txt.", saveError: nil, attachmentNotice: "Could not read a.txt.",
            savedText: nil, isZen: true)
        XCTAssertEqual(held.text, "Could not read a.txt.", "said once")
    }
}
