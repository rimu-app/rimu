import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A key given right after a click, a menu item or another key finds the same
/// as one given once that is done.
@MainActor
final class AtThePressTests: XCTestCase {
    /// Something other than a command that a click or a key starts.
    private enum Press: String, CaseIterable {
        case menuOpenInTab, menuArchive, menuMarkUnread, menuStar, menuBlock, menuRemoveSearch, menuMarkAllRead
        case accessibleArchive, accessibleActivate, accessibleOutboxRow
        case sort, clearSearch, leaveSearch
        case pickFolder, pickLabel, snoozeUntil, snoozeFromMenuBar, confirmDeletion
        case showInOutbox, showHeld, cancelInOutbox, spotlight
        case collapse, disclosure, expandMessage, toggleMessage
        case inviteAnswer, unsubscribeMail, paletteMarkAllRead

        /// The command given after it.
        var next: MailCommand {
            switch self {
            case .menuOpenInTab, .menuArchive, .accessibleArchive, .accessibleActivate, .sort, .clearSearch, .leaveSearch,
                .pickFolder, .pickLabel, .snoozeUntil, .snoozeFromMenuBar, .confirmDeletion, .spotlight:
                return .archive
            case .accessibleOutboxRow, .showInOutbox, .showHeld:
                return .trash
            case .collapse, .disclosure:
                return .next
            case .expandMessage, .toggleMessage:
                return .nextInThread
            case .cancelInOutbox, .menuMarkUnread, .menuStar, .menuBlock, .menuRemoveSearch, .menuMarkAllRead,
                .inviteAnswer, .unsubscribeMail, .paletteMarkAllRead:
                return .undo
            }
        }
    }

    /// Make the app and bring it to where something is pressed.
    ///
    /// - Parameter press: What will be.
    /// - Returns: The fake, the app, and what the click or key does.
    private func prepare(
        _ press: Press
    ) async throws -> (FakeMailService, AppModel, @MainActor () throws -> Task<Void, Never>) {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let point: CGPoint = CGPoint(x: 100, y: 100)
        /// Choose an item of a row's menu.
        func menu(_ item: RowMenuItem, on subject: RowMenuSubject) -> @MainActor () throws -> Task<Void, Never> {
            {
                if case .savedSearch(let id) = subject {
                    model.openSavedSearchMenu(id, at: point)
                } else {
                    model.openRowMenu(subject, at: point)
                }
                return model.startRowMenu(try XCTUnwrap(model.rowMenuPress(item), "\(item) in \(model.rowMenu?.entries ?? [])"))
            }
        }
        /// Show the results of a search that finds 8 and 9.
        func search() async throws {
            service.setSearchHits("plan", [8, 9])
            model.updateSearch("plan")
            try await QuickReplyFixtures.waitUntil { model.list.isSearch && model.list.rows.count == 2 }
        }
        switch press {
        case .menuOpenInTab:
            return (service, model, menu(.openInNewTab, on: .conversation(8)))
        case .menuArchive:
            return (service, model, menu(.archive, on: .conversation(7)))
        case .menuMarkUnread:
            await model.start(.toggleStar).value
            return (service, model, menu(.markUnread, on: .conversation(8)))
        case .menuStar:
            await model.start(.markUnread).value
            return (service, model, menu(.star, on: .conversation(8)))
        case .menuBlock:
            await model.start(.toggleStar).value
            return (service, model, menu(.blockSender, on: .conversation(8)))
        case .menuRemoveSearch:
            let saved: SavedSearchInfo = try service.saveSearch(name: "Plan", query: "plan", sort: .relevance)
            await model.savedSearches.load()
            await model.start(.toggleStar).value
            return (service, model, menu(.removeSavedSearch, on: .savedSearch(saved.id)))
        case .menuMarkAllRead:
            service.addMessages([1, 2], to: 10)
            await model.refreshLive()
            await model.start(.toggleStar).value
            return (service, model, menu(.markAllRead, on: .smartMailbox(.allInboxes)))
        case .accessibleArchive:
            return (service, model, { model.startRowAccessibilityAction(.archive, on: .conversation(7), at: point) })
        case .accessibleActivate:
            return (service, model, { model.startActivating(.conversation(8)) })
        case .accessibleOutboxRow, .cancelInOutbox:
            for id: Int64 in [61, 62] {
                service.addOutboxEntry(id: id, accountID: 1, subject: "Later \(id)", to: [], notBefore: 4_000_000_000)
            }
            await model.outbox.refresh()
            await model.start(.toggleStar).value
            await model.startSelecting(.outbox).value
            model.outbox.select(61)
            if press == .cancelInOutbox {
                return (service, model, { model.startCancellingOutgoing(61) })
            }
            return (service, model, { model.startActivating(.outgoing(62)) })
        case .sort:
            try await search()
            await model.open(8)
            return (service, model, { model.startSorting(by: .oldestFirst) })
        case .clearSearch:
            try await search()
            await model.open(8)
            return (service, model, { model.startClearingSearch() })
        case .leaveSearch:
            try await search()
            return (service, model, { model.startOnSearchResults() })
        case .pickFolder:
            await model.start(.move).value
            let archive: MoveDestination = try XCTUnwrap(model.movePicker?.destinations.first { $0.mailboxID == 11 })
            return (service, model, { model.startChoice(.destination(archive)) })
        case .pickLabel:
            await model.start(.move).value
            return (service, model, { model.startChoice(.create(name: "New")) })
        case .snoozeUntil:
            await model.start(.snooze).value
            return (service, model, { model.startChosenSnooze(until: Date(timeIntervalSince1970: 4_000_000_000)) })
        case .snoozeFromMenuBar:
            return (service, model, { model.startSnoozing(until: Date(timeIntervalSince1970: 4_000_000_000)) })
        case .confirmDeletion:
            await model.selectMailbox(12)
            await model.open(31)
            await model.start(.trash).value
            let request: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: model.mainWindow))
            return (service, model, { model.startConfirmedDeletion(request) })
        case .showInOutbox:
            for id: Int64 in [61, 62] {
                service.addOutboxEntry(id: id, accountID: 1, subject: "Later \(id)", to: [], status: .failed)
            }
            return (service, model, { model.startOutgoingLink(.openInOutbox, for: 62) })
        case .showHeld:
            service.addOutboxEntry(id: 61, accountID: 1, subject: "Later", to: [], notBefore: 4_000_000_000)
            await model.outbox.refresh()
            return (service, model, { model.startShowingHeldMessages() })
        case .spotlight:
            return (service, model, { model.startOpeningSpotlightItem(SystemSearchIdentifier.make(messageID: 8)) })
        case .collapse, .disclosure:
            service.setThread([7, 8], threadId: 100)
            await model.refreshLive()
            await model.open(try XCTUnwrap(model.list.rows.first { $0.threadId == 100 }).id)
            await model.handleThreadKey(.expand)
            await model.start(.next).value
            let row: UInt64 = try XCTUnwrap(model.list.selectedID)
            return (
                service, model,
                { press == .collapse ? model.startThreadKey(.collapse) : model.startTogglingThread(row) }
            )
        case .expandMessage, .toggleMessage:
            service.setThread([7, 8, 9], threadId: 100)
            await model.refreshLive()
            await model.open(try XCTUnwrap(model.list.rows.first { $0.threadId == 100 }).id)
            let other: UInt64 = try XCTUnwrap(model.reader.state.messages.first { !$0.isExpanded }).id
            return (service, model, { press == .expandMessage ? model.startExpanding(other) : model.startToggling(other) })
        case .inviteAnswer:
            service.setInviteCard(
                RimuUI.InviteCard(
                    title: "Review", start: .allDay(year: 2026, month: 12, day: 2), end: nil, location: nil,
                    organizerName: "Anna", guestNames: [], youAreGuest: true, state: .unanswered), for: 7)
            service.setInviteReply(organizer: "Anna", previous: nil)
            await model.invites.loadCard(for: 7)
            await model.start(.toggleStar).value
            let row: MessageRow = try XCTUnwrap(model.reader.state.row)
            return (service, model, { model.startAnswering(.accepted, for: row, in: model.reader) })
        case .unsubscribeMail:
            service.setUnsubscribeOffer(
                UnsubscribeOffer(
                    sender: "news@example.com", ownAddress: "w@work.example", method: .email(address: "leave@example.com"),
                    senderVerified: true), for: 7)
            await model.unsubscribe.loadOffer(for: 7)
            await model.start(.toggleStar).value
            let row: MessageRow = try XCTUnwrap(model.reader.state.row)
            return (service, model, { model.startUnsubscribing(from: row, in: model.reader) })
        case .paletteMarkAllRead:
            service.addMessages([1, 2], to: 10)
            await model.refreshLive()
            await model.start(.toggleStar).value
            let entry: PaletteEntry = PaletteEntry(
                id: "read", title: "Mark All as Read", icon: .inbox, shortcut: nil, section: .actions,
                action: .markAllRead(.mailboxes([10])), disabledReason: nil)
            return (service, model, { model.startPaletteEntry(entry) })
        }
    }

    /// Everything a click or key starts, with a key right after it.
    func testAKeyRightAfterFindsWhatWasPressed() async throws {
        for press in Press.allCases {
            var states: [[String]] = []
            for waits in [true, false] {
                let (service, model, run) = try await prepare(press)
                let before: [String] = CommandOrderFixtures.state(service, model)
                let first: Task<Void, Never> = try run()
                if waits {
                    await first.value
                    XCTAssertNotEqual(CommandOrderFixtures.state(service, model), before, "\(press) does something")
                }
                let second: Task<Void, Never> = model.start(press.next)
                await first.value
                await second.value
                states.append(CommandOrderFixtures.state(service, model))
            }
            for (inOrder, atOnce) in zip(states[0], states[1]) where inOrder != atOnce {
                XCTFail("\(press), then \(press.next): \(atOnce) instead of \(inOrder)")
            }
            XCTAssertEqual(states[0].count, states[1].count, "\(press)")
        }
    }

    /// 7 and 8 are one conversation, and the search finds 8 alone: once it is
    /// opened in a tab the next key is about the conversation, however it was
    /// opened. In the list it is about the hit.
    func testAKeyAfterAResultOpenedInATab() async throws {
        for waits in [true, false] {
            for way in ["⌘Return", "⇧O", "⌥-click", "menu", "none"] {
                let name: String = "\(way), waits: \(waits)"
                let (service, model) = await CommandOrderFixtures.makeApp()
                service.setThread([7, 8], threadId: 100)
                service.setSearchHits("plan", [8])
                model.updateSearch("plan")
                try await QuickReplyFixtures.waitUntil { model.list.isSearch && model.list.rows.map(\.id) == [8] }
                await model.open(8)
                switch way {
                case "⌘Return":
                    XCTAssertTrue(model.openSelectedResultInTab(), name)
                case "⇧O":
                    model.start(.openInNewTab)
                case "⌥-click":
                    model.startClick(8, .openInTab)
                case "menu":
                    model.openRowMenu(.conversation(8), at: .zero)
                    model.startRowMenu(model.rowMenuPress(.openInNewTab))
                default:
                    break
                }
                if waits, way != "none" {
                    try await QuickReplyFixtures.waitUntil { model.tabs.active?.reader.state.messages.count == 2 }
                }
                await model.start(.archive).value
                XCTAssertEqual(service.ids(in: 10).sorted(), way == "none" ? [7, 9] : [9], name)
                XCTAssertTrue(model.tabs.tabs.isEmpty, name)
            }
        }
    }

    /// Return in the search field and a mailbox chosen by a click take the keyboard at once.
    func testTheSearchFieldIsLeftAtOnce() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        service.setSearchHits("plan", [8, 9])
        model.updateSearch("plan")
        try await QuickReplyFixtures.waitUntil { model.list.isSearch && model.list.rows.count == 2 }
        let leaving: Task<Void, Never> = model.startOnSearchResults()
        XCTAssertEqual(model.list.selectedID, 8)
        XCTAssertEqual(model.focusRequest, .list)
        await leaving.value
        let clearing: Task<Void, Never> = model.startClearingSearch()
        XCTAssertEqual(model.searchText, "")
        await clearing.value
        XCTAssertFalse(model.list.isSearch)
    }
}
