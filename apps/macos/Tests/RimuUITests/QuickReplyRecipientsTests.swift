import AppKit
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The quick reply's recipients row: the address input after "+" or the
/// "Cc" link, its keys and suggestions, and the wrapping layout.
@MainActor
final class QuickReplyRecipientsTests: XCTestCase {
    /// An open reply (To: sender1@example.com) over the shared fixtures.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model and its quick reply.
    private func openReply(_ service: FakeMailService) async throws -> (AppModel, QuickReplyModel) {
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.reply)
        return (model, try XCTUnwrap(model.reader.quickReply))
    }

    /// Return turns a valid typed address into a chip and leaves the input
    /// open and empty; an invalid one stays typed.
    func testReturnMakesAChipOnlyOfAValidAddress() async throws {
        let (model, quick) = try await openReply(QuickReplyFixtures.makeService())
        quick.openAddressInput(.to)
        XCTAssertEqual(quick.addressInput, .to)

        quick.compose.typeAddress("nope", in: .to)
        XCTAssertTrue(model.handleQuickReplyKey(.compose(.accept)), "Return is taken, so it does nothing else")
        XCTAssertEqual(quick.compose.chips(in: .to).count, 1)
        XCTAssertEqual(quick.compose.typing(in: .to), "nope")

        quick.compose.typeAddress("anna@example.org", in: .to)
        XCTAssertTrue(model.handleQuickReplyKey(.compose(.accept)))
        XCTAssertEqual(quick.compose.chips(in: .to).map(\.label), ["sender1@example.com", "anna@example.org"])
        XCTAssertEqual(quick.compose.typing(in: .to), "")
        XCTAssertEqual(quick.addressInput, .to, "the input stays ready")
    }

    /// The row always shows To; Cc and Bcc show while they have recipients
    /// or their input is open, for every address field.
    func testCcAndBccShowWhileTheyHaveRecipients() async throws {
        let (_, quick) = try await openReply(QuickReplyFixtures.makeService())
        XCTAssertEqual(AddressField.allCases.filter(quick.showsRecipients), [.to])

        quick.compose.typeAddress("erin@example.com,", in: .bcc)
        XCTAssertEqual(AddressField.allCases.filter(quick.showsRecipients), [.to, .bcc])
        quick.compose.typeAddress("dora@example.com,", in: .cc)
        XCTAssertEqual(AddressField.allCases.filter(quick.showsRecipients), [.to, .cc, .bcc])

        quick.compose.removeChip(at: 0, in: .bcc)
        quick.compose.removeChip(at: 0, in: .cc)
        XCTAssertEqual(AddressField.allCases.filter(quick.showsRecipients), [.to])
        quick.openAddressInput(.cc)
        XCTAssertEqual(AddressField.allCases.filter(quick.showsRecipients), [.to, .cc])
    }

    /// A comma after a valid address makes a chip; after an invalid one it is dropped.
    func testCommaFinishesAValidAddress() async throws {
        let (_, quick) = try await openReply(QuickReplyFixtures.makeService())
        let compose: ComposeModel = quick.compose
        compose.typeAddress("bad,", in: .to)
        XCTAssertEqual(compose.typing(in: .to), "bad", "the comma is dropped")
        XCTAssertEqual(compose.chips(in: .to).count, 1)
        compose.typeAddress("carl@example.com,", in: .to)
        XCTAssertEqual(compose.chips(in: .to).map(\.label), ["sender1@example.com", "carl@example.com"])
        XCTAssertEqual(compose.typing(in: .to), "")
    }

    /// Return and Tab take the selected suggestion (the first at first).
    func testSuggestionsBecomeChips() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.setAddressBook([
            Person(name: "Anna Petrova", email: "anna@petrova.studio"),
            Person(name: "Andrew Lin", email: "andrew@lin.example"),
        ])
        let (model, quick) = try await openReply(service)
        quick.openAddressInput(.to)
        quick.compose.typeAddress("an", in: .to)
        try await QuickReplyFixtures.waitUntil { quick.compose.suggester.isShowing }
        XCTAssertEqual(quick.compose.suggester.highlighted, 0, "the first is selected")

        XCTAssertTrue(model.handleQuickReplyKey(.compose(.down)))
        XCTAssertTrue(model.handleQuickReplyKey(.compose(.tab)))
        XCTAssertEqual(quick.compose.chips(in: .to).last?.entry, "andrew@lin.example")
        XCTAssertFalse(quick.compose.suggester.isShowing)
        XCTAssertEqual(RecipientSuggestionsView.row(for: Person(name: "Anna Petrova", email: "a@p.s")).person?.name, "Anna Petrova")
    }

    /// Tab finishes the address, closes the input and moves the keyboard to
    /// the body, where Return is the text's own (a new line).
    func testTabMovesToTheBodyWhereReturnIsANewLine() async throws {
        let (model, quick) = try await openReply(QuickReplyFixtures.makeService())
        quick.openAddressInput(.to)
        quick.compose.typeAddress("anna@example.org", in: .to)
        let before: Int = quick.bodyFocusRequests

        XCTAssertTrue(model.handleQuickReplyKey(.compose(.tab)))
        XCTAssertEqual(quick.compose.chips(in: .to).map(\.label), ["sender1@example.com", "anna@example.org"])
        XCTAssertNil(quick.addressInput, "the input closes")
        XCTAssertEqual(quick.bodyFocusRequests, before + 1, "the body takes the keyboard")
        XCTAssertFalse(model.handleQuickReplyKey(.compose(.accept)), "Return goes on to the text")
        XCTAssertFalse(model.handleQuickReplyKey(.compose(.tab)), "Tab in the body is the text's own")

        quick.openAddressInput(.to)
        XCTAssertTrue(model.handleQuickReplyKey(.compose(.tab)), "an empty input moves on too")
        XCTAssertNil(quick.addressInput)
        XCTAssertEqual(quick.bodyFocusRequests, before + 2)
        XCTAssertFalse(model.handleQuickReplyKey(.compose(.accept)))
    }

    /// Backspace in the empty input removes the last chip; with text it edits the text.
    func testBackspaceRemovesTheLastChip() async throws {
        let (model, quick) = try await openReply(QuickReplyFixtures.makeService())
        quick.openAddressInput(.to)
        quick.compose.typeAddress("x", in: .to)
        XCTAssertFalse(model.handleQuickReplyKey(.deleteBackward), "the field deletes the character")
        quick.compose.typeAddress("", in: .to)
        XCTAssertTrue(model.handleQuickReplyKey(.deleteBackward))
        XCTAssertTrue(quick.compose.chips(in: .to).isEmpty)
        XCTAssertFalse(model.handleQuickReplyKey(.deleteBackward), "nothing left to remove")
        quick.closeAddressInput()
        XCTAssertFalse(model.handleQuickReplyKey(.deleteBackward), "the body's Backspace is its own")
        XCTAssertEqual(QuickReplyKey.from(keyCode: 51, characters: "\u{7F}", modifiers: []), .deleteBackward)
        XCTAssertNil(QuickReplyKey.from(keyCode: 51, characters: "\u{7F}", modifiers: [.option]))
    }

    /// Esc in the address input closes the whole box, as Esc in the text
    /// does; closing the input keeps a valid typed address as a chip and
    /// drops the rest.
    func testEscapeInTheAddressInputClosesTheBox() async throws {
        let (model, quick) = try await openReply(QuickReplyFixtures.makeService())
        quick.openAddressInput(.to)
        quick.compose.typeAddress("half", in: .to)
        XCTAssertTrue(model.handleQuickReplyKey(.compose(.escape)))
        XCTAssertNil(quick.addressInput)
        XCTAssertFalse(quick.isOpen, "the box closes")
        XCTAssertEqual(quick.compose.typing(in: .to), "", "an unfinished entry is dropped")

        quick.openAddressInput(.to)
        quick.compose.typeAddress("dana@example.org", in: .to)
        quick.closeAddressInput()
        XCTAssertEqual(quick.compose.chips(in: .to).last?.entry, "dana@example.org")
    }

    /// The Cc link opens a Cc input; a chip added there is a Cc recipient.
    func testCcLinkAddsCc() async throws {
        let (_, quick) = try await openReply(QuickReplyFixtures.makeService())
        quick.openAddressInput(.cc)
        quick.compose.typeAddress("carl@example.com,", in: .cc)
        XCTAssertEqual(quick.compose.chips(in: .cc).map(\.label), ["carl@example.com"])
        quick.openAddressInput(.to)
        XCTAssertEqual(quick.addressInput, .to)
    }

    /// Items wrap onto a second line 6 below; the trailing item stays at the
    /// right end of the first line, which is shorter by it.
    func testFlowWrapsAndPinsTheTrailingItem() {
        let sizes: [CGSize] = [CGSize(width: 90, height: 26), CGSize(width: 14, height: 16), CGSize(width: 100, height: 22),
                               CGSize(width: 100, height: 22), CGSize(width: 100, height: 22)]
        let arranged: RecipientsFlow.Arrangement = RecipientsFlow.arrange(
            sizes: sizes, trailing: CGSize(width: 150, height: 18), width: 500)
        // First line: 500 - 150 - 8 = 342: 90 + 8 + 14 + 8 + 100 + 8 = 228, + 100 = 328 fits; the fifth wraps.
        XCTAssertEqual(arranged.frames[3].minY, arranged.frames[2].minY)
        XCTAssertEqual(arranged.frames[4].minX, 0)
        XCTAssertEqual(arranged.frames[4].minY, 26 + 6)
        XCTAssertEqual(arranged.trailing, CGRect(x: 350, y: 4, width: 150, height: 18))
        XCTAssertEqual(arranged.frames[1].minY, 5, "centred on its line")
        XCTAssertEqual(arranged.size, CGSize(width: 500, height: 26 + 6 + 22))
        XCTAssertEqual(QuickReplyAddressInput.width(for: ""), 120)
    }

    /// Pasting several addresses makes a chip of each; the last stays typed.
    func testPastingSeveralAddressesKeepsThemAll() async throws {
        let (_, quick) = try await openReply(QuickReplyFixtures.makeService())
        let compose: ComposeModel = quick.compose
        compose.typeAddress("Anna <anna@example.org>, nope; carl@example.com\ndora@example.com", in: .to)
        XCTAssertEqual(
            compose.chips(in: .to).map(\.label), ["sender1@example.com", "anna@example.org", "nope", "carl@example.com"])
        XCTAssertEqual(compose.chips(in: .to).map(\.isValid), [true, true, false, true])
        XCTAssertEqual(compose.typing(in: .to), "dora@example.com")

        compose.setTyping("", in: .to)
        compose.typeAddress("erin@example.com, frank@example.com,", in: .to)
        XCTAssertEqual(compose.chips(in: .to).suffix(2).map(\.label), ["erin@example.com", "frank@example.com"])
        XCTAssertEqual(compose.typing(in: .to), "")
    }
}
