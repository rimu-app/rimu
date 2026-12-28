import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// A person's details: what the card says, when it shows and what ends it.
@MainActor
final class ContactDetailsTests: XCTestCase {
    /// 2026-12-28 10:00 UTC.
    private let now: Date = Date(timeIntervalSince1970: 1_798_452_000)
    /// The calendar of the tests.
    private var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    /// A person's card.
    ///
    /// - Parameters:
    ///   - name: The name shown, if any.
    ///   - details: What the mail says.
    ///   - isOwn: Whether it is the user's own address.
    /// - Returns: The card.
    private func card(_ name: String?, _ details: ContactDetails?, isOwn: Bool = false) -> ContactCard {
        ContactCard(
            person: Person(name: name, email: "anna@example.org"), details: details, isOwn: isOwn, now: now,
            calendar: calendar)
    }

    /// The last message, then what was received and sent; a count of 0 is left out.
    func testRows() {
        let today: Int64 = Int64(now.timeIntervalSince1970) - 1080
        let both: ContactCard = card("Anna", ContactDetails(name: "Anna P", received: 42, sent: 17, lastMessage: today))
        XCTAssertEqual(both.name, "Anna", "the name shown wins")
        XCTAssertEqual(both.rows.map(\.title), ["Last message", "Received", "Sent"])
        let time: String = MessageFormatting.listDate(today, now: now, calendar: calendar)
        XCTAssertEqual(both.rows.map(\.value), ["Today, \(time)", "42", "17"])

        let received: ContactCard = card(nil, ContactDetails(name: "Anna P", received: 8, sent: 0, lastMessage: nil))
        XCTAssertEqual(received.name, "Anna P", "a name only the mail knows")
        XCTAssertEqual(received.rows, [ContactCard.Row(title: "Received", value: "8")])

        let older: ContactCard = card(nil, ContactDetails(name: nil, received: 0, sent: 1, lastMessage: today - 86_400 * 2))
        XCTAssertNil(older.name)
        XCTAssertEqual(
            older.rows.first?.value,
            MessageFormatting.listDate(today - 86_400 * 2, now: now, calendar: calendar))
    }

    /// An unknown address says so; the user's own has only who it is; the address is no name.
    func testWithoutMail() {
        XCTAssertEqual(card("anna@example.org", nil).rows, [ContactCard.Row(title: "No mail yet", value: nil)])
        XCTAssertNil(card("Anna@Example.org", nil).name)
        XCTAssertEqual(card("Me", nil, isOwn: true).rows, [])
    }

    /// The core is asked for others only, and without an address nothing shows.
    func testLookup() async {
        let service: FakeMailService = FakeMailService()
        service.setContact(ContactDetails(name: "Anna P", received: 3, sent: 0, lastMessage: nil), for: "anna@example.org")
        let lookup: ContactLookup = ContactLookup(service: service) { ["me@example.com"] }
        let anna: ContactCard? = await lookup.card(for: Person(name: nil, email: "Anna@example.org"))
        XCTAssertEqual(anna?.rows, [ContactCard.Row(title: "Received", value: "3")])
        let own: ContactCard? = await lookup.card(for: Person(name: "Me", email: "Me@example.com"))
        XCTAssertEqual(own?.rows, [])
        let nobody: ContactCard? = await lookup.card(for: Person(name: "Anna", email: ""))
        XCTAssertNil(nobody)
    }

    /// The user's own addresses are told from others as mailboxes.
    func testLookupOfAddressesOutsideASCII() async {
        let service: FakeMailService = FakeMailService()
        for email in ["r\u{e9}mi@example.test", "pat@xn--bcher-kva.example"] {
            service.setContact(ContactDetails(name: nil, received: 3, sent: 0, lastMessage: nil), for: email)
        }
        let lookup: ContactLookup = ContactLookup(service: service) { ["R\u{e9}mi@example.test", "pat@b\u{fc}cher.example"] }
        let other: ContactCard? = await lookup.card(for: Person(name: nil, email: "r\u{e9}mi@example.test"))
        XCTAssertEqual(other?.rows, [ContactCard.Row(title: "Received", value: "3")])
        for email in ["R\u{e9}mi@example.test", "pat@xn--bcher-kva.example"] {
            let own: ContactCard? = await lookup.card(for: Person(name: nil, email: email))
            XCTAssertEqual(own?.rows, [], email)
        }
    }

    /// A recipient stands for its person; an entry that is no address for none.
    func testThePersonOfARecipient() {
        let named: RecipientChip = RecipientChip(entry: "Anna P <anna@example.org>", label: "Anna P", isValid: true)
        XCTAssertEqual(named.person, Person(name: "Anna P", email: "anna@example.org"))
        let bare: RecipientChip = RecipientChip(entry: "anna@example.org", label: "anna@example.org", isValid: true)
        XCTAssertEqual(bare.person, Person(name: nil, email: "anna@example.org"))
        XCTAssertEqual(RecipientChip(entry: "nope", label: "nope", isValid: false).person.email, "")
    }

    /// The card hangs 4 under the name, takes no mouse, and goes when the pointer leaves.
    func testThePanel() async throws {
        let service: FakeMailService = FakeMailService()
        let lookup: ContactLookup = ContactLookup(service: service) { [] }
        let screen: CGRect = try XCTUnwrap(NSScreen.main).visibleFrame
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: screen.midX, y: screen.midY, width: 400, height: 200), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // On a screen, where the card has its place, but not seen.
        window.alphaValue = 0
        let name: NSView = NSView(frame: NSRect(x: 20, y: 150, width: 80, height: 22))
        window.contentView?.addSubview(name)
        window.orderFrontRegardless()
        let panel: ContactDetailsPanel = ContactDetailsPanel()
        panel.delay = .zero
        panel.isInFront = { _ in true }
        defer {
            panel.dismiss()
            window.close()
        }
        let person: Person = Person(name: "Anna", email: "anna@example.org")

        panel.pointerEntered(name, person: person, lookup: lookup, isAllowed: { false })
        await panel.task?.value
        XCTAssertNil(panel.card, "something else is open there")

        panel.pointerEntered(name, person: person, lookup: lookup, isAllowed: { true })
        await panel.task?.value
        XCTAssertEqual(panel.card?.name, "Anna")
        let shown: NSPanel = try XCTUnwrap(panel.panel)
        XCTAssertTrue(shown.isVisible)
        XCTAssertTrue(shown.ignoresMouseEvents)
        XCTAssertFalse(shown.isKeyWindow)
        let margin: NSEdgeInsets = RecipientSuggestionsPanelController.shadowMargin
        XCTAssertEqual(shown.frame.minX + margin.left, window.frame.minX + 20, accuracy: 0.5)
        XCTAssertEqual(shown.frame.maxY - margin.top, window.frame.minY + 150 - 4, accuracy: 0.5)

        panel.pointerLeft(NSView())
        XCTAssertNotNil(panel.card, "another name was left")
        panel.pointerLeft(name)
        XCTAssertNil(panel.card)
        XCTAssertFalse(shown.isVisible)

        panel.pointerEntered(name, person: person, lookup: lookup, isAllowed: { true })
        let waiting: Task<Void, Never>? = panel.task
        panel.dismiss()
        await waiting?.value
        XCTAssertNil(panel.card, "left before the card showed")
    }
}
