import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Selecting recipients in To, Cc and Bcc, and moving them between the
/// fields by keyboard, menu and dragging.
@MainActor
final class RecipientMoveTests: XCTestCase {
    /// A draft with Anna, Tom and Mira in To.
    ///
    /// - Parameters:
    ///   - cc: The Cc field's text.
    ///   - bcc: The Bcc field's text.
    /// - Returns: The compose model.
    private func makeModel(cc: String = "", bcc: String = "") throws -> ComposeModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        var draft: ComposeDraft = ComposeDraft(accountID: 1)
        draft.to = "anna@example.org, tom@example.org, mira@example.org, "
        draft.cc = cc
        draft.bcc = bcc
        return ComposeModel(draft: draft, accounts: try service.accounts(), initialFocus: .to, service: service)
    }

    /// The names before the @ of a field's recipients.
    ///
    /// - Parameters:
    ///   - field: The field.
    ///   - model: The draft.
    /// - Returns: The names, in order.
    private func names(_ field: AddressField, _ model: ComposeModel) -> [String] {
        model.chips(in: field).map { String($0.entry.prefix { $0 != "@" }) }
    }

    /// Press a recipient key in a field.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - field: The field with the keyboard.
    ///   - atStart: Whether the caret is before the typed text.
    ///   - model: The draft.
    /// - Returns: What it did.
    @discardableResult
    private func press(
        _ key: RecipientKey, in field: AddressField, atStart: Bool = true, _ model: ComposeModel
    ) -> RecipientKeyOutcome {
        model.handleRecipientKey(RecipientKeyPress(key: key, caretAtStart: atStart), typingIn: field)
    }

    // MARK: Selecting

    /// A click selects one, ⌘ click adds or takes away, ⇧ click selects up to there.
    func testClicksSelect() throws {
        let model: ComposeModel = try makeModel()
        model.clickRecipient(at: 1, in: .to, .select)
        XCTAssertEqual(model.selectedRecipients(in: .to), [1])
        XCTAssertEqual(model.selectedRecipients(in: .cc), [])
        model.clickRecipient(at: 0, in: .to, .toggle)
        XCTAssertEqual(model.selectedRecipients(in: .to), [0, 1])
        model.clickRecipient(at: 1, in: .to, .toggle)
        XCTAssertEqual(model.selectedRecipients(in: .to), [0])
        model.clickRecipient(at: 2, in: .to, .extend)
        XCTAssertEqual(model.selectedRecipients(in: .to), [0, 1, 2])
        model.clickRecipient(at: 2, in: .to, .select)
        XCTAssertEqual(model.selectedRecipients(in: .to), [2])
        model.clickRecipient(at: 2, in: .to, .toggle)
        XCTAssertFalse(model.hasRecipientSelection, "the last one taken away leaves nothing selected")
    }

    /// Only one field has a selection; ⌘ click in another one starts there.
    func testOneFieldHasTheSelection() throws {
        let model: ComposeModel = try makeModel(cc: "olga@example.org, ")
        model.clickRecipient(at: 1, in: .to, .select)
        model.clickRecipient(at: 0, in: .cc, .toggle)
        XCTAssertEqual(model.selectedRecipients(in: .to), [])
        XCTAssertEqual(model.selectedRecipients(in: .cc), [0])
    }

    /// ← before the typed text selects the last one and goes on; ⇧← takes
    /// more; → past the last one gives the keyboard back to the text.
    func testArrowsSelect() throws {
        let model: ComposeModel = try makeModel()
        XCTAssertEqual(press(.previous(extending: false), in: .to, atStart: false, model), .ignored, "inside the text ← moves the caret")
        XCTAssertEqual(press(.previous(extending: false), in: .cc, model), .ignored, "no recipients there")
        XCTAssertEqual(press(.next(extending: false), in: .to, model), .ignored)
        XCTAssertEqual(press(.previous(extending: false), in: .to, model), .handled)
        XCTAssertEqual(model.selectedRecipients(in: .to), [2])
        press(.previous(extending: true), in: .to, model)
        press(.previous(extending: true), in: .to, model)
        press(.previous(extending: true), in: .to, model)
        XCTAssertEqual(model.selectedRecipients(in: .to), [0, 1, 2], "it stops at the first")
        press(.next(extending: true), in: .to, model)
        XCTAssertEqual(model.selectedRecipients(in: .to), [1, 2])
        press(.next(extending: false), in: .to, model)
        XCTAssertEqual(model.selectedRecipients(in: .to), [2])
        XCTAssertEqual(press(.next(extending: false), in: .to, model), .handled)
        XCTAssertFalse(model.hasRecipientSelection)
    }

    /// Typing, a changed list and Esc end the selection; Esc then does not close the window.
    func testWhatEndsTheSelection() throws {
        let model: ComposeModel = try makeModel()
        model.clickRecipient(at: 1, in: .to, .select)
        model.setTyping("", in: .to)
        XCTAssertTrue(model.hasRecipientSelection, "a field that takes the keyboard reports its text again")
        model.setTyping("o", in: .to)
        XCTAssertFalse(model.hasRecipientSelection)

        model.clickRecipient(at: 1, in: .to, .select)
        model.removeChip(at: 0, in: .to)
        XCTAssertFalse(model.hasRecipientSelection)

        model.clickRecipient(at: 1, in: .to, .select)
        XCTAssertEqual(model.handle(.escape, typingIn: .to), .handled)
        XCTAssertFalse(model.hasRecipientSelection)
        XCTAssertEqual(model.handle(.escape, typingIn: .to), .close)
    }

    // MARK: Moving by keyboard

    /// ⌥↓ twice takes the selected ones from To over Cc to Bcc: they stay
    /// selected, go to the end, and the Cc row they leave empty closes.
    func testKeysMoveToTheNextField() throws {
        let model: ComposeModel = try makeModel(bcc: "olga@example.org, ")
        model.clickRecipient(at: 0, in: .to, .select)
        model.clickRecipient(at: 2, in: .to, .toggle)
        XCTAssertEqual(press(.moveDown, in: .to, model), .moved(to: .cc))
        XCTAssertEqual(names(.to, model), ["tom"])
        XCTAssertEqual(names(.cc, model), ["anna", "mira"])
        XCTAssertTrue(model.showsCc)
        XCTAssertEqual(model.selectedRecipients(in: .cc), [0, 1])

        XCTAssertEqual(press(.moveDown, in: .cc, model), .moved(to: .bcc))
        XCTAssertEqual(names(.bcc, model), ["olga", "anna", "mira"])
        XCTAssertEqual(model.selectedRecipients(in: .bcc), [1, 2])
        XCTAssertFalse(model.showsCc)
        XCTAssertEqual(press(.moveDown, in: .bcc, model), .handled, "there is no field after Bcc")
        XCTAssertEqual(names(.bcc, model).count, 3)

        XCTAssertEqual(press(.moveUp, in: .bcc, model), .moved(to: .cc))
        XCTAssertEqual(press(.moveUp, in: .cc, model), .moved(to: .to))
        XCTAssertEqual(names(.to, model), ["tom", "anna", "mira"])
        XCTAssertTrue(model.showsBcc, "Olga is still there")
        XCTAssertEqual(press(.moveUp, in: .to, model), .handled)
    }

    /// Without a selection the keys are the text's own.
    func testKeysWithoutASelection() throws {
        let model: ComposeModel = try makeModel()
        for key: RecipientKey in [.moveUp, .moveDown, .remove, .copy] {
            XCTAssertEqual(press(key, in: .to, model), .ignored, "\(key)")
        }
        XCTAssertEqual(names(.to, model), ["anna", "tom", "mira"])
    }

    /// ⌫ removes the selected ones, ⌘C copies their addresses.
    func testRemoveAndCopy() throws {
        let model: ComposeModel = try makeModel()
        var copied: [String] = []
        model.copyText = { copied.append($0) }
        model.clickRecipient(at: 0, in: .to, .select)
        model.clickRecipient(at: 1, in: .to, .extend)
        press(.copy, in: .to, model)
        XCTAssertEqual(copied, ["anna@example.org, tom@example.org"])
        XCTAssertEqual(model.selectedRecipients(in: .to), [0, 1])
        press(.remove, in: .to, model)
        XCTAssertEqual(names(.to, model), ["mira"])
        XCTAssertFalse(model.hasRecipientSelection)
    }

    /// An address the field already has stays in it once, where it was.
    func testAnAddressAlreadyThereStaysOnce() throws {
        let model: ComposeModel = try makeModel(cc: "Tom R <TOM@example.org>, olga@example.org, ")
        model.moveRecipients(at: [0, 1], from: .to, to: .cc)
        XCTAssertEqual(names(.to, model), ["mira"])
        XCTAssertEqual(model.chips(in: .cc).map(\.entry), ["Tom R <TOM@example.org>", "olga@example.org", "anna@example.org"])
    }

    /// Addresses are compared as mailboxes: a local part with other letters
    /// than ASCII exactly, so nobody is dropped for another person, and a
    /// domain in either spelling.
    func testAddressesAreComparedAsMailboxes() throws {
        let model: ComposeModel = try makeModel(cc: "Rémi@example.test, pat@bücher.example, ", bcc: "rémi@example.test, ")
        model.moveRecipients(at: [0], from: .bcc, to: .cc)
        XCTAssertEqual(model.chips(in: .cc).map(\.entry), ["Rémi@example.test", "pat@bücher.example", "rémi@example.test"])
        XCTAssertEqual(model.selectedRecipients(in: .cc), [2])

        XCTAssertEqual(
            RecipientTokens.appending(["pat@xn--bcher-kva.example"], to: "pat@bücher.example, "), "pat@bücher.example, ")
        XCTAssertNil(RecipientTokens.position(of: "nope", in: ["anna@example.org"]))
        XCTAssertEqual(RecipientTokens.position(of: "Nope", in: ["anna@example.org", "nope"]), 1)
    }

    /// What is being typed stays where it is typed; a whole address typed in
    /// the other field becomes a recipient before the moved one.
    func testTypedTextStays() throws {
        let model: ComposeModel = try makeModel(cc: "olga@example.org")
        model.setTyping("mich", in: .to)
        model.moveRecipients(at: [0], from: .to, to: .cc)
        XCTAssertEqual(model.typing(in: .to), "mich")
        XCTAssertEqual(names(.cc, model), ["olga", "anna"])
        XCTAssertEqual(model.typing(in: .cc), "")
        model.setTyping("bo", in: .cc)
        model.moveRecipients(at: [0], from: .to, to: .cc)
        XCTAssertEqual(names(.cc, model), ["olga", "anna", "tom"])
        XCTAssertEqual(model.typing(in: .cc), "bo")
    }

    /// An entry that is not an address moves too, and a name picked from the suggestions stays with its address.
    func testAnInvalidEntryMoves() throws {
        let model: ComposeModel = try makeModel(cc: "nope, ")
        model.moveRecipients(at: [0], from: .cc, to: .bcc)
        XCTAssertEqual(model.chips(in: .bcc), [RecipientChip(entry: "nope", label: "nope", isValid: false)])
        XCTAssertFalse(model.showsCc)
    }

    /// A message handed over to be sent is not changed, and Zen has only To.
    func testNothingMovesInZen() throws {
        let model: ComposeModel = try makeModel()
        model.setZen(true)
        model.clickRecipient(at: 0, in: .to, .select)
        XCTAssertEqual(press(.moveDown, in: .to, model), .handled)
        XCTAssertFalse(model.beginRecipientDrag(at: 0, in: .to, grab: .zero, point: .zero))
        XCTAssertEqual(names(.to, model).count, 3)
        XCTAssertEqual(RecipientMenuItem.items(for: .to, canMove: model.canMoveRecipients), [.copy, .remove])
    }

    // MARK: The menu

    /// The menu offers the other fields in order, with the key where ⌥↑ or ⌥↓ does the same.
    func testMenuItems() {
        XCTAssertEqual(RecipientMenuItem.items(for: .to, canMove: true), [.move(.cc), .move(.bcc), .copy, .remove])
        XCTAssertEqual(RecipientMenuItem.items(for: .cc, canMove: true), [.move(.to), .move(.bcc), .copy, .remove])
        XCTAssertEqual(RecipientMenuItem.items(for: .bcc, canMove: true), [.move(.to), .move(.cc), .copy, .remove])
        XCTAssertEqual(RecipientMenuItem.move(.cc).key(from: .to), "⌥ ↓")
        XCTAssertNil(RecipientMenuItem.move(.bcc).key(from: .to))
        XCTAssertEqual(RecipientMenuItem.move(.to).key(from: .cc), "⌥ ↑")
        XCTAssertEqual(RecipientMenuItem.copy.title(count: 1), "Copy Address")
        XCTAssertEqual(RecipientMenuItem.copy.title(count: 2), "Copy Addresses")
        XCTAssertEqual(RecipientMenuItem.move(.bcc).title(count: 2), "Move to Bcc")
    }

    /// Each item does its part for the selected ones.
    func testMenuChoices() throws {
        let model: ComposeModel = try makeModel()
        var copied: [String] = []
        model.copyText = { copied.append($0) }
        model.clickRecipient(at: 1, in: .to, .select)
        model.chooseRecipientMenu(.copy)
        XCTAssertEqual(copied, ["tom@example.org"])
        model.chooseRecipientMenu(.move(.bcc))
        XCTAssertEqual(names(.bcc, model), ["tom"])
        XCTAssertEqual(model.selectedRecipients(in: .bcc), [0])
        model.chooseRecipientMenu(.remove)
        XCTAssertEqual(names(.bcc, model), [])
        XCTAssertEqual(names(.to, model), ["anna", "mira"])
    }

    // MARK: Dragging

    /// Where the rows are in the drag tests: To, Cc and Bcc under each other, 40 high.
    ///
    /// - Parameter model: The draft that gets them.
    private func layRows(_ model: ComposeModel) {
        for (index, field) in AddressField.allCases.enumerated() {
            model.recipientZones.set(CGRect(x: 0, y: CGFloat(index) * 40, width: 400, height: 40), for: .row(field))
        }
    }

    /// Dragging opens Cc and Bcc; a drop puts the recipient there, and the row left empty closes again.
    func testDragToAHiddenField() throws {
        let model: ComposeModel = try makeModel()
        XCTAssertFalse(model.showsRow(.cc))
        XCTAssertTrue(model.beginRecipientDrag(at: 1, in: .to, grab: CGSize(width: 5, height: 4), point: CGPoint(x: 50, y: 20)))
        layRows(model)
        XCTAssertEqual(AddressField.allCases.filter(model.showsRow), AddressField.allCases)
        XCTAssertNil(model.recipientDrag?.target, "over its own row it goes nowhere")
        model.dragRecipients(to: CGPoint(x: 60, y: 100))
        XCTAssertEqual(model.recipientDrag?.target, .bcc)
        model.dragRecipients(to: CGPoint(x: 60, y: 60))
        XCTAssertEqual(model.recipientDrag?.target, .cc)
        XCTAssertTrue(model.isCarried(1, in: .to))
        XCTAssertFalse(model.isCarried(0, in: .to))
        XCTAssertEqual(names(.to, model), ["anna", "tom", "mira"], "nothing moves before the drop")

        XCTAssertEqual(model.dropRecipients(at: CGPoint(x: 60, y: 60)), .cc)
        XCTAssertEqual(names(.cc, model), ["tom"])
        XCTAssertEqual(AddressField.allCases.filter(model.showsRow), [.to, .cc])
        XCTAssertNil(model.recipientDrag)
    }

    /// Esc, or a drop outside the other fields, leaves everything as it was.
    func testDragThatGoesNowhere() throws {
        let model: ComposeModel = try makeModel()
        layRows(model)
        model.beginRecipientDrag(at: 0, in: .to, grab: .zero, point: .zero)
        model.dragRecipients(to: CGPoint(x: 60, y: 60))
        XCTAssertEqual(model.handle(.escape), .handled)
        XCTAssertNil(model.recipientDrag)
        model.dragRecipients(to: CGPoint(x: 60, y: 60))
        XCTAssertNil(model.dropRecipients(at: CGPoint(x: 60, y: 60)), "the button is still down, but the drag is over")

        model.beginRecipientDrag(at: 0, in: .to, grab: .zero, point: .zero)
        model.dragRecipients(to: CGPoint(x: 60, y: 60))
        XCTAssertNil(model.dropRecipients(at: CGPoint(x: 60, y: 400)), "where the button is let go of decides")
        XCTAssertEqual(names(.to, model), ["anna", "tom", "mira"])
        XCTAssertFalse(model.showsRow(.cc))
    }

    /// A selected recipient takes the other selected ones along; one that is not selected goes alone.
    func testDragCarriesTheSelection() throws {
        let model: ComposeModel = try makeModel()
        layRows(model)
        model.clickRecipient(at: 0, in: .to, .select)
        model.clickRecipient(at: 1, in: .to, .toggle)
        model.beginRecipientDrag(at: 1, in: .to, grab: .zero, point: .zero)
        XCTAssertEqual(model.recipientDrag?.chips.map(\.label), ["tom@example.org", "anna@example.org"], "the one under the pointer is in front")
        model.dropRecipients(at: CGPoint(x: 60, y: 60))
        XCTAssertEqual(names(.cc, model), ["anna", "tom"], "they keep their order")

        model.clickRecipient(at: 0, in: .cc, .select)
        model.beginRecipientDrag(at: 1, in: .cc, grab: .zero, point: .zero)
        model.dropRecipients(at: CGPoint(x: 60, y: 10))
        XCTAssertEqual(names(.to, model), ["mira", "tom"])
        XCTAssertEqual(names(.cc, model), ["anna"])
    }

    /// A slot that moves away as it opens stays the target while the pointer is where it was.
    func testTheTargetHoldsWhenItsSlotWraps() {
        let zones: RecipientZones = RecipientZones()
        let small: CGRect = CGRect(x: 300, y: 0, width: 60, height: 22)
        zones.set(small, for: .slot(.cc))
        let point: CGPoint = CGPoint(x: 320, y: 10)
        let first: RecipientZones.Hit? = zones.hit(at: point, from: .to, holding: nil)
        XCTAssertEqual(first, RecipientZones.Hit(field: .cc, frame: small))
        zones.set(CGRect(x: 0, y: 30, width: 130, height: 30), for: .slot(.cc))
        XCTAssertEqual(zones.hit(at: point, from: .to, holding: first), first)
        XCTAssertNil(zones.hit(at: CGPoint(x: 200, y: 10), from: .to, holding: first))
        zones.set(nil, for: .slot(.cc))
        XCTAssertNil(zones.hit(at: CGPoint(x: 20, y: 40), from: .to, holding: nil))
    }

    // MARK: Keys

    /// The key presses, with the modifiers the arrow keys always carry.
    func testKeyPresses() {
        let arrow: NSEvent.ModifierFlags = [.numericPad, .function]
        XCTAssertEqual(RecipientKey.from(keyCode: 123, characters: nil, modifiers: arrow), .previous(extending: false))
        XCTAssertEqual(RecipientKey.from(keyCode: 123, characters: nil, modifiers: arrow.union(.shift)), .previous(extending: true))
        XCTAssertEqual(RecipientKey.from(keyCode: 124, characters: nil, modifiers: arrow), .next(extending: false))
        XCTAssertEqual(RecipientKey.from(keyCode: 125, characters: nil, modifiers: arrow.union(.option)), .moveDown)
        XCTAssertEqual(RecipientKey.from(keyCode: 126, characters: nil, modifiers: arrow.union(.option)), .moveUp)
        XCTAssertNil(RecipientKey.from(keyCode: 125, characters: nil, modifiers: arrow))
        XCTAssertNil(RecipientKey.from(keyCode: 123, characters: nil, modifiers: arrow.union(.command)))
        XCTAssertEqual(RecipientKey.from(keyCode: 51, characters: nil, modifiers: []), .remove)
        XCTAssertEqual(RecipientKey.from(keyCode: 117, characters: nil, modifiers: [.function]), .remove)
        XCTAssertEqual(RecipientKey.from(keyCode: 8, characters: "c", modifiers: .command), .copy)
        XCTAssertNil(RecipientKey.from(keyCode: 8, characters: "c", modifiers: []))
    }

    // MARK: The quick reply

    /// In the quick reply the address input goes with the moved recipients,
    /// Cc and Bcc show while dragging, and Esc ends the selection before it closes the box.
    func testQuickReply() async throws {
        let app: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService())
        await app.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(app.reader.quickReply)
        let compose: ComposeModel = quick.compose
        quick.openAddressInput(.to)
        XCTAssertTrue(app.handleQuickReplyKey(.recipient(RecipientKeyPress(key: .previous(extending: false), caretAtStart: true))))
        XCTAssertEqual(compose.selectedRecipients(in: .to), [0])
        XCTAssertTrue(app.handleQuickReplyKey(.recipient(RecipientKeyPress(key: .moveDown, caretAtStart: true))))
        XCTAssertEqual(compose.chips(in: .cc).map(\.entry), ["sender1@example.com"])
        XCTAssertEqual(quick.addressInput, .cc)
        XCTAssertEqual(compose.selectedRecipients(in: .cc), [0], "opening the input there keeps the selection")

        XCTAssertTrue(app.handleQuickReplyKey(.compose(.escape)))
        XCTAssertFalse(compose.hasRecipientSelection)
        XCTAssertEqual(quick.addressInput, .cc)
        XCTAssertTrue(quick.isOpen)

        quick.closeAddressInput()
        XCTAssertFalse(app.handleQuickReplyKey(.recipient(RecipientKeyPress(key: .previous(extending: false), caretAtStart: true))))
        XCTAssertEqual(AddressField.allCases.filter(quick.showsRecipients), [.to, .cc])
        compose.beginRecipientDrag(at: 0, in: .cc, grab: .zero, point: .zero)
        XCTAssertEqual(AddressField.allCases.filter(quick.showsRecipients), AddressField.allCases)
        compose.cancelRecipientDrag()
        XCTAssertEqual(AddressField.allCases.filter(quick.showsRecipients), [.to, .cc])

        quick.openAddressInput(.cc)
        compose.clickRecipient(at: 0, in: .cc, .select)
        quick.closeAddressInput()
        XCTAssertFalse(compose.hasRecipientSelection, "a click away ends it")
    }
}
