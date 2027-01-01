import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The remote content note (Figma 78:196): its text and links per state, and
/// the reader's transitions between blocked, loaded once and always.
@MainActor
final class RemoteContentTests: XCTestCase {
    /// A note for given counts.
    ///
    /// - Parameters:
    ///   - remote: The loading state.
    ///   - loadable: Whether loadable remote content exists.
    ///   - images: Remote images.
    ///   - trackers: Trackers stripped.
    ///   - sender: The sender's address.
    ///   - trust: Whether "Always for this sender" can apply.
    ///   - onlyOnRequest: Whether no sender's rule applies to the message.
    /// - Returns: The note.
    private func note(
        _ remote: RemoteLoading, loadable: Bool = true, images: UInt32 = 14, trackers: UInt32 = 3,
        sender: String = "anna@example.com", trust: SenderTrust = .verified, onlyOnRequest: Bool = false
    ) -> RemoteContentNote {
        RemoteContentNote(
            remote: remote, hasRemoteContent: loadable, remoteImages: images, trackers: trackers, sender: sender,
            senderTrust: trust, isOnlyOnRequest: onlyOnRequest)
    }

    /// Blocked: counts with singulars, zero parts left out; Load once and Always.
    func testBlockedText() {
        XCTAssertEqual(note(.blocked).summary, "Remote content blocked · 14 images, 3 trackers")
        XCTAssertEqual(note(.blocked, images: 1, trackers: 1).summary, "Remote content blocked · 1 image, 1 tracker")
        XCTAssertEqual(note(.blocked, trackers: 0).summary, "Remote content blocked · 14 images")
        XCTAssertEqual(note(.blocked, images: 0).summary, "Remote content blocked · 3 trackers")
        XCTAssertEqual(note(.blocked, images: 0, trackers: 0).summary, "Remote content blocked")
        XCTAssertEqual(note(.blocked).actions, [.loadOnce, .alwaysForSender])
        XCTAssertEqual(note(.blocked).icon, .shield)
        XCTAssertEqual(note(.blocked).place, .banner)
    }

    /// Loaded once, and the popover's sentence for an always-loaded sender.
    func testLoadedText() {
        XCTAssertEqual(note(.loadedOnce).summary, "Loaded for this message · 3 trackers blocked")
        XCTAssertEqual(note(.loadedOnce, trackers: 1).summary, "Loaded for this message · 1 tracker blocked")
        XCTAssertEqual(note(.loadedOnce, trackers: 0).summary, "Loaded for this message")
        XCTAssertEqual(note(.loadedOnce).actions, [.alwaysForSender, .blockAgain])
        XCTAssertEqual(note(.loadedOnce).icon, .shield)
        XCTAssertEqual(note(.alwaysForSender).summary, "Always loaded for anna@example.com.")
        XCTAssertEqual(note(.alwaysForSender, trackers: 0).summary, "Always loaded for anna@example.com.")
        XCTAssertEqual(note(.alwaysForSender).actions, [.stop])
        XCTAssertEqual(note(.alwaysForSender).icon, .shield)
        XCTAssertEqual(RemoteContentNote.buttonTitle, "Remote content")
        XCTAssertEqual(RemoteContentNote.popoverHeading, "REMOTE CONTENT")
        XCTAssertEqual(RemoteContentAction.allCases.map(\.title), ["Load once", "Always for this sender", "Block again", "Stop"])
    }

    /// No sender: no "Always for this sender". Only trackers: the note shows
    /// without links. Nothing remote: no note. An always-loaded sender: the
    /// sender row's button, whatever the message holds.
    func testWhenShownAndWhichLinks() {
        XCTAssertEqual(note(.blocked, sender: "").actions, [.loadOnce])
        XCTAssertEqual(note(.loadedOnce, sender: "").actions, [.blockAgain])
        let trackersOnly: RemoteContentNote = note(.blocked, loadable: false, images: 0, trackers: 1)
        XCTAssertEqual(trackersOnly.place, .banner)
        XCTAssertEqual(trackersOnly.summary, "Remote content blocked · 1 tracker")
        XCTAssertEqual(trackersOnly.actions, [])
        XCTAssertEqual(note(.blocked, loadable: false, images: 0, trackers: 0).place, .hidden)
        XCTAssertEqual(note(.loadedOnce).place, .banner)
        XCTAssertEqual(note(.loadedOnce, loadable: false, images: 0, trackers: 0).place, .banner)
        XCTAssertEqual(note(.alwaysForSender).place, .senderRow)
        XCTAssertEqual(note(.alwaysForSender, loadable: false, images: 0, trackers: 0).place, .senderRow)
    }

    /// The line stays for a blocked or once-loaded message whatever the
    /// sender's trust; only an always-loaded sender moves to the sender row.
    func testPlaceForEveryStateAndTrust() {
        for trust: SenderTrust in [.verified, .notVerified, .junk, .noSender] {
            for remote: RemoteLoading in [.blocked, .loadedOnce, .alwaysForSender] {
                let expected: RemoteContentPlace
                switch remote {
                case .blocked, .loadedOnce:
                    expected = .banner
                case .alwaysForSender:
                    expected = .senderRow
                }
                XCTAssertEqual(note(remote, trust: trust).place, expected, "\(remote) \(trust)")
            }
        }
    }

    /// The popover's tracker count line: only where trackers were blocked
    /// and none can be listed; the singular at one.
    func testTrackersBlockedCount() {
        XCTAssertEqual(note(.alwaysForSender).trackersBlockedCount, "3 trackers blocked")
        XCTAssertEqual(note(.alwaysForSender, trackers: 1).trackersBlockedCount, "1 tracker blocked")
        XCTAssertNil(note(.alwaysForSender, trackers: 0).trackersBlockedCount)
        let listed: RemoteContentNote = RemoteContentNote(
            remote: .alwaysForSender, hasRemoteContent: true, remoteImages: 14, trackers: 3, sender: "anna@example.com",
            trackerNames: ["Mailchimp"], blockedTrackers: [BlockedTracker(vendor: "Mailchimp", host: "list-manage.com")])
        XCTAssertNil(listed.trackersBlockedCount, "the rows stand for the count")
    }

    /// The remote content popover opens for one message at a time, closes
    /// on a second press, Esc or a click away, and never shows with
    /// another popover of the reader.
    func testRemoteContentPopoverState() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2], to: 10)
        let reader: ReaderModel = ReaderModel(service: service)
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertNil(reader.remoteContentPopover)

        reader.toggleRemoteContent(for: 1)
        XCTAssertEqual(reader.remoteContentPopover, 1)
        reader.toggleRemoteContent(for: 1)
        XCTAssertNil(reader.remoteContentPopover)
        reader.toggleRemoteContent(for: 1)
        reader.toggleRemoteContent(for: 2)
        XCTAssertEqual(reader.remoteContentPopover, 2, "another message's closes the first")
        reader.closeRemoteContent()
        XCTAssertNil(reader.remoteContentPopover)

        let others: [(name: String, toggle: (ReaderModel) -> Void, isOpen: (ReaderModel) -> Bool)] = [
            ("trackers", { $0.toggleTrackers(for: 1) }, { $0.trackersPopover != nil }),
            ("why", { $0.toggleWhy(for: 1) }, { $0.whyPopover != nil }),
            ("unsubscribe", { $0.toggleUnsubscribe(for: 1) }, { $0.unsubscribePopover != nil }),
            ("translation", { $0.toggleTranslationMenu(for: 1) }, { $0.translationMenu != nil }),
            ("invite", { $0.toggleInviteMenu(for: 1) }, { $0.inviteMenu != nil }),
            ("more", { $0.toggleMessageMenu(for: 1) }, { $0.messageMenu != nil }),
        ]
        for other in others {
            reader.toggleRemoteContent(for: 1)
            other.toggle(reader)
            XCTAssertNil(reader.remoteContentPopover, "\(other.name) closes it")
            XCTAssertTrue(other.isOpen(reader), other.name)
            reader.toggleRemoteContent(for: 1)
            XCTAssertFalse(other.isOpen(reader), "it closes \(other.name)")
            XCTAssertEqual(reader.remoteContentPopover, 1)
            reader.closeRemoteContent()
        }

        reader.toggleRemoteContent(for: 1)
        await reader.show(FakeMailService.row(id: 2, read: true), conversation: false)
        XCTAssertNil(reader.remoteContentPopover, "another message closes it")
        reader.toggleRemoteContent(for: 2)
        reader.clear()
        XCTAssertNil(reader.remoteContentPopover)
    }

    /// The row's items for every loading state and sender trust (Figma
    /// "Remote content note", States "Blocked unverified" and "Loaded once
    /// unverified"): the (i) button takes the place of "Always for this
    /// sender" for a sender that is not verified or a message in Junk.
    func testItemsForEveryStateAndTrust() {
        let remotes: [RemoteLoading] = [.blocked, .loadedOnce, .alwaysForSender]
        let trusts: [SenderTrust] = [.verified, .notVerified, .junk, .noSender]
        for remote in remotes {
            for trust in trusts {
                let sender: String = trust == .noSender ? "" : "anna@example.com"
                let items: [RemoteContentItem] = note(remote, sender: sender, trust: trust).items
                let expected: [RemoteContentItem]
                switch (remote, trust) {
                case (.blocked, .verified):
                    expected = [.link(.loadOnce), .link(.alwaysForSender)]
                case (.blocked, .notVerified), (.blocked, .junk):
                    expected = [.link(.loadOnce), .why]
                case (.blocked, .noSender):
                    expected = [.link(.loadOnce)]
                case (.loadedOnce, .verified):
                    expected = [.link(.alwaysForSender), .link(.blockAgain)]
                case (.loadedOnce, .notVerified), (.loadedOnce, .junk):
                    expected = [.why, .link(.blockAgain)]
                case (.loadedOnce, .noSender):
                    expected = [.link(.blockAgain)]
                case (.alwaysForSender, .verified), (.alwaysForSender, .notVerified), (.alwaysForSender, .junk),
                    (.alwaysForSender, .noSender):
                    expected = [.link(.stop)]
                }
                XCTAssertEqual(items, expected, "\(remote) \(trust)")
            }
        }
    }

    /// "Always for this sender" is never offered for a sender that is not
    /// verified or a message in Junk, whatever the state; the summary stays
    /// as in the existing rows.
    func testAlwaysNeverOfferedWithoutVerifiedSender() {
        for trust: SenderTrust in [.notVerified, .junk] {
            for remote: RemoteLoading in [.blocked, .loadedOnce, .alwaysForSender] {
                XCTAssertFalse(note(remote, trust: trust).actions.contains(.alwaysForSender), "\(remote) \(trust)")
            }
            XCTAssertEqual(note(.blocked, trust: trust).actions, [.loadOnce])
            XCTAssertEqual(note(.loadedOnce, trust: trust).actions, [.blockAgain])
            XCTAssertEqual(note(.blocked, trust: trust).summary, "Remote content blocked · 14 images, 3 trackers")
            XCTAssertEqual(note(.blocked, trust: trust).icon, .shield)
        }
        XCTAssertEqual(note(.blocked, sender: "anna@example.com", trust: .noSender).actions, [.loadOnce], "no sender, no rule")
        let trackersOnly: RemoteContentNote = note(.blocked, loadable: false, images: 0, trackers: 1, trust: .notVerified)
        XCTAssertEqual(trackersOnly.items, [], "nothing to load: no links and no (i)")
    }

    /// A message that loads only on request (encrypted mail) is offered "Load
    /// once" and "Block again" alone, whoever sent it, with the same text.
    func testOnlyOnRequestOffersNoRule() {
        for trust: SenderTrust in [.verified, .notVerified, .junk, .noSender] {
            let blocked: RemoteContentNote = note(.blocked, trust: trust, onlyOnRequest: true)
            XCTAssertEqual(blocked.items, [.link(.loadOnce)], "\(trust)")
            XCTAssertEqual(blocked.summary, note(.blocked, trust: trust).summary)
            XCTAssertNil(blocked.why, "\(trust)")
            XCTAssertEqual(note(.loadedOnce, trust: trust, onlyOnRequest: true).items, [.link(.blockAgain)], "\(trust)")
        }
        XCTAssertEqual(note(.blocked, loadable: false, images: 0, trackers: 1, onlyOnRequest: true).items, [])
    }

    /// An encrypted message of an always-allowed sender in the reader: "Load
    /// once" works, and storing a rule from it, as a late Retry would, does nothing.
    func testEncryptedMessageLoadsOnlyOnce() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setRemote(images: 2, trackers: 0, sender: "anna@example.com", for: 1)
        service.setOnlyOnRequest(1)
        let reader: ReaderModel = ReaderModel(service: service)
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(RemoteContentNote(body: try body(reader)).items, [.link(.loadOnce)])

        try await reader.perform(.alwaysForSender, on: 1)
        XCTAssertTrue(service.remoteSenderCalls.isEmpty, "no rule is stored that this message would not follow")
        XCTAssertEqual(try body(reader).remote, .blocked)

        try await reader.perform(.loadOnce, on: 1)
        XCTAssertEqual(try body(reader).remote, .loadedOnce)
        XCTAssertEqual(RemoteContentNote(body: try body(reader)).items, [.link(.blockAgain)])
    }

    /// The popover's heading and text for each reason; none where the (i) is not shown.
    func testWhyTexts() {
        let unverified: RemoteContentWhy? = note(.blocked, sender: "hello@northside.example", trust: .notVerified).why
        XCTAssertEqual(unverified?.heading, "SENDER NOT VERIFIED")
        XCTAssertEqual(
            unverified?.text,
            "Your mail provider couldn’t confirm this message is from hello@northside.example, so its images don’t load automatically.")
        let junk: RemoteContentWhy? = note(.loadedOnce, trust: .junk).why
        XCTAssertEqual(junk?.heading, "IN JUNK")
        XCTAssertEqual(junk?.text, "Images never load automatically for messages in Junk.")
        XCTAssertNil(note(.blocked, trust: .verified).why)
        XCTAssertNil(note(.blocked, sender: "", trust: .noSender).why)
        XCTAssertEqual(RemoteContentItem.why.accessibilityLabel, "Why")
    }

    /// The note of a rendered body takes the body's sender trust.
    func testNoteTakesTheBodysTrust() {
        let body: RenderedBody = RenderedBody(
            document: "", hasRemoteContent: true, remoteImages: 2, trackers: 0, trackerNames: [], blockedTrackers: [],
            remote: .blocked, sender: "anna@example.com", senderTrust: .junk, needsLightPaper: false)
        XCTAssertEqual(RemoteContentNote(body: body).items, [.link(.loadOnce), .why])
    }

    /// The (i) popover opens for one message at a time, closes on a second
    /// press, Esc or a click away, and the trackers popover and it never show together.
    func testWhyPopoverState() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2], to: 10)
        let reader: ReaderModel = ReaderModel(service: service)
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertNil(reader.whyPopover)

        reader.toggleWhy(for: 1)
        XCTAssertEqual(reader.whyPopover, 1)
        reader.toggleWhy(for: 1)
        XCTAssertNil(reader.whyPopover)

        reader.toggleWhy(for: 1)
        reader.toggleTrackers(for: 1)
        XCTAssertNil(reader.whyPopover, "the trackers popover closes the (i) popover")
        XCTAssertEqual(reader.trackersPopover, 1)
        reader.toggleWhy(for: 1)
        XCTAssertNil(reader.trackersPopover, "and the other way round")
        XCTAssertEqual(reader.whyPopover, 1)

        reader.closeWhy()
        XCTAssertNil(reader.whyPopover)

        reader.toggleWhy(for: 1)
        await reader.show(FakeMailService.row(id: 2, read: true), conversation: false)
        XCTAssertNil(reader.whyPopover, "another message closes it")
        reader.toggleWhy(for: 2)
        reader.clear()
        XCTAssertNil(reader.whyPopover)
    }

    /// An always-allowed sender whose message is not verified stays blocked
    /// in the reader and is offered the (i), never "Always for this sender";
    /// "Load once" still works.
    func testUnverifiedAlwaysSenderStaysBlocked() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setRemote(images: 2, trackers: 0, sender: "anna@example.com", for: 1)
        service.setSenderTrust(.notVerified, for: 1)
        try service.setRemoteSender(address: "anna@example.com", always: true)
        let reader: ReaderModel = ReaderModel(service: service)
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(try body(reader).remote, .blocked)
        XCTAssertEqual(RemoteContentNote(body: try body(reader)).items, [.link(.loadOnce), .why])

        try await reader.perform(.loadOnce, on: 1)
        XCTAssertEqual(try body(reader).remote, .loadedOnce)
        XCTAssertEqual(RemoteContentNote(body: try body(reader)).items, [.why, .link(.blockAgain)])
    }

    /// The reader moves between the states through the core: Load once renders
    /// with remote content, Block again without, Always sets the sender rule,
    /// Stop removes it and renders blocked.
    func testReaderTransitions() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setRemote(images: 2, trackers: 1, sender: "anna@example.com", for: 1)
        let reader: ReaderModel = ReaderModel(service: service)
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(try body(reader).remote, .blocked)
        XCTAssertEqual(try body(reader).hasRemoteContent, true)

        try await reader.perform(.loadOnce, on: 1)
        XCTAssertEqual(try body(reader).remote, .loadedOnce)
        XCTAssertEqual(service.renderRequests.last?.allowRemote, true)

        try await reader.perform(.blockAgain, on: 1)
        XCTAssertEqual(try body(reader).remote, .blocked)
        XCTAssertEqual(service.renderRequests.last?.allowRemote, false)

        try await reader.perform(.alwaysForSender, on: 1)
        XCTAssertEqual(service.remoteSenderCalls.last?.address, "anna@example.com")
        XCTAssertEqual(service.remoteSenderCalls.last?.always, true)
        XCTAssertEqual(try body(reader).remote, .alwaysForSender)

        try await reader.perform(.stop, on: 1)
        XCTAssertEqual(service.remoteSenderCalls.last?.always, false)
        XCTAssertEqual(try body(reader).remote, .blocked)
        XCTAssertEqual(service.renderRequests.last?.allowRemote, false)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// The rendered body of the reader's only message.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: The body.
    private func body(_ reader: ReaderModel) throws -> RenderedBody {
        guard case .loaded(let body) = reader.state.messages.first?.body else {
            throw NoBody()
        }
        return body
    }

    /// The reader has no rendered body.
    private struct NoBody: Error {}
}
