import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A hand-typed address in a compose window's To, Cc or Bcc becomes a chip on
/// Return, on Tab and when the field loses the keyboard; text that is not an
/// address stays as typed. Over the fake service: nothing is read from a
/// mail store and nothing is sent.
@MainActor
final class ComposeRecipientCommitTests: XCTestCase {
    /// A fake with one account and an address book.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.setAddressBook([
            Person(name: "Anna Petrova", email: "anna@petrova.studio"),
            Person(name: nil, email: "info@re.rt.example"),
        ])
        return service
    }

    /// A compose model over the fake with no debounces.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model.
    private func makeCompose(_ service: FakeMailService) -> ComposeModel {
        ComposeModel(
            draft: ComposeDraft(accountID: 1),
            accounts: (try? service.accounts()) ?? [],
            initialFocus: .to,
            service: service,
            previewDebounce: .zero,
            suggestionDebounce: .zero
        )
    }

    // MARK: Return

    /// Return in an address field turns a valid typed address into a chip,
    /// in each of the three fields, and the key is used up (the field keeps
    /// the keyboard and its text is not selected).
    func testReturnMakesAChipOfATypedAddress() async {
        for field: AddressField in [.to, .cc, .bcc] {
            let compose: ComposeModel = makeCompose(makeService())
            compose.setTyping("sales@re.rt", in: field)
            await compose.suggester.task?.value
            XCTAssertFalse(compose.suggester.isShowing, "nobody in the address book matches")

            XCTAssertEqual(compose.handle(.accept, typingIn: field), .handled)

            XCTAssertEqual(compose.chips(in: field).map(\.label), ["sales@re.rt"])
            XCTAssertTrue(compose.chips(in: field).allSatisfy(\.isValid))
            XCTAssertEqual(compose.typing(in: field), "", "the input is empty for the next address")
        }
    }

    /// A second address typed after the first chip becomes the second chip.
    func testReturnAddsAfterExistingChips() {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("a@x.org", in: .to)
        XCTAssertEqual(compose.handle(.accept, typingIn: .to), .handled)
        compose.setTyping("  b@y.org ", in: .to)
        XCTAssertEqual(compose.handle(.accept, typingIn: .to), .handled)
        XCTAssertEqual(compose.chips(in: .to).map(\.label), ["a@x.org", "b@y.org"])
        XCTAssertEqual(compose.draft.info().to, ["a@x.org", "b@y.org"])
    }

    /// Return on text that is not an address leaves it as typed, makes no
    /// chip and is still used up; so is Return in an empty input.
    func testReturnKeepsTextThatIsNotAnAddress() {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("not an address", in: .to)

        XCTAssertEqual(compose.handle(.accept, typingIn: .to), .handled)

        XCTAssertTrue(compose.chips(in: .to).isEmpty)
        XCTAssertEqual(compose.typing(in: .to), "not an address")
        XCTAssertEqual(compose.draft.to, "not an address")

        XCTAssertEqual(compose.handle(.accept, typingIn: .cc), .handled)
        XCTAssertEqual(compose.draft.cc, "")
    }

    /// With suggestions showing, Return takes the highlighted one, not the text typed.
    func testReturnPrefersTheHighlightedSuggestion() async {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("info@re.rt", in: .to)
        // The typed text is a valid address and also matches a person.
        compose.setTyping("info@re.rt.ex", in: .to)
        await compose.suggester.task?.value
        XCTAssertEqual(compose.suggester.selected?.email, "info@re.rt.example")

        XCTAssertEqual(compose.handle(.accept, typingIn: .to), .handled)

        XCTAssertEqual(compose.draft.to, "info@re.rt.example, ")
        XCTAssertFalse(compose.suggester.isShowing)
    }

    /// An address typed while the list still answers earlier text is kept:
    /// the person highlighted for the earlier text does not replace it, on
    /// Return, on Tab or with a comma.
    func testAnOldSuggestionDoesNotReplaceATypedAddress() async {
        let finishes: [(ComposeModel) -> Void] = [
            { _ = $0.handle(.accept, typingIn: .to) },
            { _ = $0.handle(.tab, typingIn: .to) },
            { $0.setTyping("andrew@new.example,", in: .to) },
        ]
        for finish in finishes {
            let compose: ComposeModel = makeCompose(makeService())
            compose.setTyping("an", in: .to)
            await compose.suggester.task?.value
            XCTAssertEqual(compose.suggester.selected?.email, "anna@petrova.studio")
            compose.setTyping("andrew@new.example", in: .to)

            finish(compose)

            XCTAssertEqual(compose.draft.info().to, ["andrew@new.example"])
        }
    }

    /// An address that begins like a known one is kept too, until the list answers it.
    func testATypedAddressInsideAKnownOneIsKept() async {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("info", in: .to)
        await compose.suggester.task?.value
        compose.setTyping("info@re.rt", in: .to)

        XCTAssertEqual(compose.handle(.accept, typingIn: .to), .handled)

        XCTAssertEqual(compose.draft.info().to, ["info@re.rt"])
    }

    /// Text that is not an address takes no person it does not fit.
    func testAnOldSuggestionThatNoLongerFitsIsNotTaken() async {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("an", in: .to)
        await compose.suggester.task?.value
        compose.setTyping("and", in: .to)

        XCTAssertEqual(compose.handle(.accept, typingIn: .to), .handled)

        XCTAssertTrue(compose.chips(in: .to).isEmpty)
        XCTAssertEqual(compose.typing(in: .to), "and")
    }

    /// Typing on towards the highlighted person and pressing Return at once still takes them.
    func testTypingOnTowardsTheSuggestionTakesIt() async {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("pet", in: .to)
        await compose.suggester.task?.value
        compose.setTyping("Petrov", in: .to)

        XCTAssertEqual(compose.handle(.accept, typingIn: .to), .handled)

        XCTAssertEqual(compose.draft.info().to, ["anna@petrova.studio"])
    }

    /// Return outside the address fields (the subject, the text) is as
    /// before: used only by the suggestion list.
    func testReturnElsewhereIsLeftAlone() {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("info@re.rt", in: .to)
        XCTAssertEqual(compose.handle(.accept), .ignored)
        XCTAssertEqual(compose.handle(.accept, typingIn: nil), .ignored)
        XCTAssertTrue(compose.chips(in: .to).isEmpty)
        XCTAssertEqual(compose.typing(in: .to), "info@re.rt")
    }

    // MARK: Tab

    /// Tab makes the chip and is passed on, so the keyboard moves to the next field.
    func testTabMakesAChipAndMovesOn() {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("info@re.rt", in: .bcc)

        XCTAssertEqual(compose.handle(.tab, typingIn: .bcc), .ignored, "Tab goes on to move the keyboard")

        XCTAssertEqual(compose.chips(in: .bcc).map(\.label), ["info@re.rt"])
        XCTAssertEqual(compose.typing(in: .bcc), "")
    }

    /// Tab on text that is not an address moves on and leaves the text.
    func testTabKeepsTextThatIsNotAnAddress() {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("someone", in: .to)
        XCTAssertEqual(compose.handle(.tab, typingIn: .to), .ignored)
        XCTAssertTrue(compose.chips(in: .to).isEmpty)
        XCTAssertEqual(compose.typing(in: .to), "someone")
    }

    /// With suggestions showing, Tab takes the highlighted one and stays in the field, as before.
    func testTabPrefersTheHighlightedSuggestion() async {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("ann", in: .to)
        await compose.suggester.task?.value
        XCTAssertTrue(compose.suggester.isShowing)

        XCTAssertEqual(compose.handle(.tab, typingIn: .to), .handled)

        XCTAssertEqual(compose.draft.to, "anna@petrova.studio, ")
        XCTAssertEqual(compose.chips(in: .to).map(\.label), ["Anna Petrova"])
    }

    // MARK: Leaving the field

    /// A field that loses the keyboard turns a valid typed address into a chip.
    func testLeavingTheFieldMakesAChip() {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("info@re.rt", in: .to)

        compose.leaveAddressField(.to)

        XCTAssertEqual(compose.chips(in: .to).map(\.label), ["info@re.rt"])
        XCTAssertEqual(compose.typing(in: .to), "")
    }

    /// Leaving keeps text that is not an address, and an empty field stays empty.
    func testLeavingTheFieldKeepsTextThatIsNotAnAddress() {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("a@x.org", in: .to)
        compose.leaveAddressField(.to)
        compose.setTyping("half typ", in: .to)

        compose.leaveAddressField(.to)
        compose.leaveAddressField(.cc)

        XCTAssertEqual(compose.chips(in: .to).map(\.label), ["a@x.org"])
        XCTAssertEqual(compose.typing(in: .to), "half typ")
        XCTAssertEqual(compose.draft.cc, "")
    }

    /// Leaving closes the field's suggestions without taking one: only what
    /// was typed counts, here a name that is not an address.
    func testLeavingTheFieldTakesNoSuggestion() async {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("ann", in: .to)
        await compose.suggester.task?.value
        XCTAssertTrue(compose.suggester.isShowing)

        compose.leaveAddressField(.to)

        XCTAssertFalse(compose.suggester.isShowing)
        XCTAssertTrue(compose.chips(in: .to).isEmpty)
        XCTAssertEqual(compose.typing(in: .to), "ann")
    }

    /// Leaving one field leaves another field's suggestions and text alone.
    func testLeavingAFieldLeavesTheOthersAlone() async {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("c@z.org", in: .cc)
        compose.setTyping("ann", in: .to)
        await compose.suggester.task?.value

        compose.leaveAddressField(.bcc)

        XCTAssertTrue(compose.suggester.isShowing)
        XCTAssertEqual(compose.typing(in: .cc), "c@z.org")
    }

    /// The window's focus value names its address field; the subject has none.
    func testFocusMapsToItsAddressField() {
        XCTAssertEqual(ComposeFieldFocus.to.addressField, .to)
        XCTAssertEqual(ComposeFieldFocus.cc.addressField, .cc)
        XCTAssertEqual(ComposeFieldFocus.bcc.addressField, .bcc)
        XCTAssertNil(ComposeFieldFocus.subject.addressField)
        for field: AddressField in [.to, .cc, .bcc] {
            XCTAssertEqual(ComposeFieldFocus(field).addressField, field)
        }
    }

    // MARK: Separators and the quick reply

    /// A comma or semicolon still finishes the entry.
    func testSeparatorsStillMakeChips() {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("a@x.org,", in: .to)
        compose.setTyping("b@y.org;", in: .to)
        XCTAssertEqual(compose.chips(in: .to).map(\.label), ["a@x.org", "b@y.org"])
    }

    /// The quick reply's own leave is unchanged: it drops text that is not an address.
    func testFinishTypingStillDropsInvalidText() {
        let compose: ComposeModel = makeCompose(makeService())
        compose.setTyping("half typ", in: .to)
        compose.finishTyping(in: .to)
        XCTAssertEqual(compose.draft.to, "")
    }
}
