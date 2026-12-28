import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The recipient suggestions show whole: under their input, in a window of
/// their own that reaches past a small compose window, above the input only
/// when the screen has no room below, and scrolling when the room is short.
@MainActor
final class RecipientSuggestionsPanelTests: XCTestCase {
    /// A screen's usable area for the placement tests.
    private let screen: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 860)

    /// Place a six-row card for an input.
    ///
    /// - Parameter anchor: The input's frame on the screen.
    /// - Returns: The placement.
    private func place(_ anchor: CGRect) -> PopoverPlacement {
        PopoverPlacement.place(
            anchor: anchor, size: CGSize(width: 320, height: 228), within: screen, gap: 4, minimumHeight: 48)
    }

    /// With room below, the card hangs under the input, left-aligned, 4 below.
    func testOpensBelowTheInput() {
        let placement: PopoverPlacement = place(CGRect(x: 300, y: 600, width: 200, height: 18))
        XCTAssertEqual(placement.side, .below)
        XCTAssertEqual(placement.frame, CGRect(x: 300, y: 600 - 4 - 228, width: 320, height: 228))
    }

    /// Near the bottom of the screen it opens above, whole.
    func testOpensAboveWhenThereIsNoRoomBelow() {
        let placement: PopoverPlacement = place(CGRect(x: 300, y: 100, width: 200, height: 18))
        XCTAssertEqual(placement.side, .above)
        XCTAssertEqual(placement.frame, CGRect(x: 300, y: 122, width: 320, height: 228))
    }

    /// With too little room on both sides it takes the larger one and is cut to it.
    func testShrinksToTheRoomItHas() {
        let short: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 300)
        let placement: PopoverPlacement = PopoverPlacement.place(
            anchor: CGRect(x: 300, y: 160, width: 200, height: 18), size: CGSize(width: 320, height: 228),
            within: short, gap: 4, minimumHeight: 48)
        XCTAssertEqual(placement.side, .below)
        XCTAssertEqual(placement.frame, CGRect(x: 300, y: 0, width: 320, height: 156))
        XCTAssertTrue(short.contains(placement.frame))
    }

    /// It never leaves the screen sideways, and keeps a row's height at least.
    func testStaysOnTheScreen() {
        XCTAssertEqual(place(CGRect(x: 1300, y: 600, width: 120, height: 18)).frame.maxX, 1440)
        XCTAssertEqual(place(CGRect(x: -50, y: 600, width: 120, height: 18)).frame.minX, 0)
        let cramped: PopoverPlacement = PopoverPlacement.place(
            anchor: CGRect(x: 0, y: 10, width: 100, height: 18), size: CGSize(width: 320, height: 228),
            within: CGRect(x: 0, y: 0, width: 400, height: 40), gap: 4, minimumHeight: 48)
        XCTAssertEqual(cramped.frame.height, 48)
    }

    /// The card's height is its rows and padding (Figma: 36 pt rows, padding 6).
    func testCardHeight() {
        XCTAssertEqual(RecipientSuggestionsView.height(rows: 3), 120)
        XCTAssertEqual(RecipientSuggestionsView.height(rows: 6), 228)
    }

    /// In a compose window of the smallest size the card is a child window
    /// under the To input and reaches below the window instead of being cut off.
    func testPanelReachesPastASmallWindow() async throws {
        let service: FakeMailService = FakeMailService()
        service.setAddressBook((1...6).map { Person(name: "Person \($0)", email: "sa\($0)@example.org") })
        let suggester: RecipientSuggester = RecipientSuggester(service: service, debounce: .zero)
        suggester.update(field: .to, token: "sa", exclude: [])
        await suggester.task?.value
        XCTAssertEqual(suggester.suggestions.count, 6)

        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 200, y: 300, width: 640, height: 420), styleMask: [.titled], backing: .buffered, defer: true)
        let root: NSView = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        window.contentView = root
        // The To input: 86 from the left, 97 from the top of a 420 pt window.
        let anchor: RecipientSuggestionsAnchor.AnchorView = RecipientSuggestionsAnchor.AnchorView(
            frame: NSRect(x: 86, y: 305, width: 400, height: 18))
        anchor.controller.visibleFrame = { _ in CGRect(x: 0, y: 0, width: 1440, height: 860) }
        var picked: [Int] = []
        anchor.suggester = suggester
        anchor.onPick = { picked.append($0) }
        root.addSubview(anchor)
        XCTAssertFalse(anchor.controller.isShowing, "nothing shows until asked")

        anchor.isShowing = true
        anchor.refresh()
        let input: CGRect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let card: CGRect = try XCTUnwrap(anchor.controller.cardFrame)
        XCTAssertEqual(card.minX, input.minX, "left-aligned with the input")
        XCTAssertEqual(card.maxY, input.minY - 4, "4 below the input")
        XCTAssertEqual(card.size, CGSize(width: 320, height: 228), "all six rows")
        let panel: NSPanel = try XCTUnwrap(anchor.controller.panel)
        XCTAssertTrue(panel.parent === window, "a child window moves with the compose window")
        XCTAssertFalse(panel.canBecomeKey, "the keyboard stays in the input")
        XCTAssertTrue(panel.frame.contains(card))

        // A window only 120 pt tall: the card hangs below the window's bottom edge.
        window.setFrame(NSRect(x: 200, y: 600, width: 640, height: 120), display: false)
        anchor.setFrameOrigin(NSPoint(x: 86, y: 40))
        let low: CGRect = try XCTUnwrap(anchor.controller.cardFrame)
        XCTAssertLessThan(low.minY, window.frame.minY, "past the window's edge")
        XCTAssertEqual(low.height, 228)

        anchor.isShowing = false
        anchor.refresh()
        XCTAssertNil(anchor.controller.cardFrame)
        XCTAssertNil(panel.parent)
        XCTAssertTrue(picked.isEmpty)
    }

    /// People in the draft already do not take the place of others.
    func testPeopleInTheDraftDoNotShortenTheList() async {
        let service: FakeMailService = FakeMailService()
        service.setAddressBook((1...16).map { Person(name: "Pat \($0)", email: "pat\($0)@example.org") })
        let suggester: RecipientSuggester = RecipientSuggester(service: service, debounce: .zero)
        suggester.update(field: .cc, token: "pat", exclude: (1...8).map { "PAT\($0)@example.org" })
        await suggester.task?.value
        XCTAssertEqual(suggester.suggestions.map(\.email), (9...14).map { "pat\($0)@example.org" })
        suggester.update(field: .cc, token: "pat", exclude: ["pat2@example.org"])
        await suggester.task?.value
        XCTAssertEqual(suggester.suggestions.map(\.email), [1, 3, 4, 5, 6, 7].map { "pat\($0)@example.org" })
    }

    /// Names wider than the card do not widen it or its rows: the card stays
    /// `RecipientSuggestionsView.width` wide, and a row offered the room
    /// inside the card's padding takes no more than that (the name is cut
    /// short instead), so avatars and the selection stay inside the card.
    func testLongNamesDoNotWidenTheCard() async throws {
        let service: FakeMailService = FakeMailService()
        service.setAddressBook([
            Person(name: "'Amazon Web Services' via AWS Accounts Owners", email: "aws-owners@example.com"),
            Person(name: "Standard Chartered Alerts", email: "onlinebanking.sg@example.com"),
            Person(name: "Olga Example", email: "olga@example.com"),
        ])
        let suggester: RecipientSuggester = RecipientSuggester(service: service, debounce: .zero)
        suggester.update(field: .to, token: "example", exclude: [])
        await suggester.task?.value
        XCTAssertEqual(suggester.suggestions.count, 3)

        let card: NSHostingController<RecipientSuggestionsView> = NSHostingController(
            rootView: RecipientSuggestionsView(suggester: suggester, height: nil, onPick: { _ in }))
        XCTAssertEqual(card.view.fittingSize.width, RecipientSuggestionsView.width)
        XCTAssertEqual(card.view.fittingSize.height, RecipientSuggestionsView.height(rows: 3))

        // The fixed-width card hides a row that is too wide (it is centred
        // and sticks out on both sides), so each row is measured on its own.
        let room: CGSize = CGSize(
            width: RecipientSuggestionsView.width - 2 * RecipientSuggestionsView.padding,
            height: RecipientSuggestionsView.rowHeight)
        for person in suggester.suggestions {
            let row: NSHostingController<SearchHintRowView> = NSHostingController(
                rootView: SearchHintRowView(row: RecipientSuggestionsView.row(for: person), isSelected: false, onChoose: {}))
            let size: CGSize = row.sizeThatFits(in: room)
            XCTAssertLessThanOrEqual(size.width, room.width, "the row of \(person.email) fits the card")
            XCTAssertEqual(size.height, room.height)
        }
    }
}
