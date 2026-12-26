import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Quick filters of the mailbox list through the app model over the fake
/// service (Figma "43 · Quick filters"): switching filters, what stays
/// listed, where the buttons show and the commands.
@MainActor
final class QuickFilterTests: XCTestCase {
    /// A fake with one account: an inbox with unread 1...3 and read 4...6
    /// (5 starred), an archive with 7 and a Drafts mailbox.
    ///
    /// - Returns: The fake.
    private func makeService() throws -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 12, accountID: 1, name: "Drafts", kind: .drafts)
        service.addMessages([1, 2, 3], to: 10, read: false)
        service.addMessages([4, 5, 6], to: 10, read: true)
        service.addMessages([7], to: 11, read: false)
        _ = try service.setStarred(mailboxId: 10, messageId: 5, starred: true)
        return service
    }

    /// A model over the fake, showing All inboxes.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The loaded model.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        return model
    }

    /// The listed message ids.
    ///
    /// - Parameter model: The model.
    /// - Returns: The ids in list order.
    private func ids(_ model: AppModel) -> [UInt64] {
        model.list.rows.map(\.id)
    }

    /// A filter narrows the list, a second click shows everything again, and
    /// switching closes the open conversation.
    func testAChipNarrowsTheListAndASecondClickShowsEverythingAgain() async throws {
        let model: AppModel = await makeModel(try makeService())
        XCTAssertTrue(model.showsQuickFilters)
        XCTAssertEqual(ids(model), [1, 2, 3, 4, 5, 6])
        await model.open(4)

        await model.toggleQuickFilter(.unread)
        XCTAssertEqual(model.list.filters, [.unread])
        XCTAssertEqual(ids(model), [1, 2, 3])
        XCTAssertNil(model.list.selection)
        XCTAssertNil(model.reader.state.row)

        await model.toggleQuickFilter(.unread)
        XCTAssertEqual(model.list.filters, [])
        XCTAssertEqual(ids(model), [1, 2, 3, 4, 5, 6])
    }

    /// Chips that are on together must all hold.
    func testChipsCombine() async throws {
        let service: FakeMailService = try makeService()
        let model: AppModel = await makeModel(service)
        await model.toggleQuickFilter(.starred)
        XCTAssertEqual(ids(model), [5])
        await model.toggleQuickFilter(.unread)
        XCTAssertEqual(model.list.filters, [.unread, .starred])
        XCTAssertEqual(ids(model), [])
        XCTAssertEqual(
            service.filteredCalls.last?.filter, ListFilter(unread: true, starred: true, attachments: false))
    }

    /// A conversation opened under "Unread" stays listed once it is read,
    /// through refreshes, until the filter is switched again.
    func testAnOpenedConversationStaysUntilTheFilterChanges() async throws {
        let service: FakeMailService = try makeService()
        let model: AppModel = await makeModel(service)
        await model.toggleQuickFilter(.unread)
        await model.open(2)
        _ = try service.setRead(mailboxId: 10, messageId: 2, read: true)
        XCTAssertEqual(model.list.keptThreads, [2])

        await model.refreshLive()
        XCTAssertEqual(ids(model), [1, 2, 3])
        XCTAssertEqual(service.filteredCalls.last?.keepThreads, [2])
        XCTAssertEqual(model.list.selectedID, 2)

        await model.toggleQuickFilter(.unread)
        await model.toggleQuickFilter(.unread)
        XCTAssertEqual(model.list.keptThreads, [])
        XCTAssertEqual(ids(model), [1, 3])
    }

    /// Opening another mailbox switches the filters off.
    func testAnotherMailboxStartsWithoutFilters() async throws {
        let model: AppModel = await makeModel(try makeService())
        await model.toggleQuickFilter(.unread)
        await model.selectMailbox(11)
        XCTAssertEqual(model.list.filters, [])
        XCTAssertEqual(ids(model), [7])
        XCTAssertTrue(model.showsQuickFilters)
    }

    /// Drafts and search results take no filters.
    func testDraftsAndSearchTakeNoFilters() async throws {
        let service: FakeMailService = try makeService()
        service.setSearchHits("invoice", [4, 2])
        let model: AppModel = await makeModel(service)
        await model.selectMailbox(12)
        XCTAssertFalse(model.showsQuickFilters)
        XCTAssertEqual(model.unavailableReason(.filterUnread), "Open a mailbox first")
        await model.perform(.filterUnread)
        XCTAssertEqual(model.list.filters, [])

        model.searchCaretReader = { 7 }
        model.updateSearch("invoice")
        await model.searchTask?.value
        XCTAssertTrue(model.list.isSearch)
        XCTAssertFalse(model.showsQuickFilters)
        await model.toggleQuickFilter(.unread)
        XCTAssertEqual(model.list.filters, [])
        XCTAssertEqual(ids(model), [4, 2])
    }

    /// Every unified mailbox but Drafts takes filters.
    func testEveryUnifiedMailboxButDraftsShowsTheChips() {
        for kind in [
            SmartMailbox.allInboxes, .starred, .snoozed, .drafts, .sent, .archive, .spam, .trash,
        ] {
            XCTAssertEqual(AppModel.takesQuickFilters(kind), kind != .drafts, "\(kind)")
        }
    }

    /// Each filter has its command, which switches it, with a title and no key.
    func testEachFilterHasACommand() async throws {
        let model: AppModel = await makeModel(try makeService())
        for filter in QuickFilter.allCases {
            let command: MailCommand = filter.command
            XCTAssertEqual(QuickFilter.switched(by: command), filter)
            XCTAssertNil(model.unavailableReason(command))
            XCTAssertEqual(command.group, .navigation)
            for preset in KeymapPreset.allCases {
                XCTAssertEqual(command.shortcutLabel(in: preset), "")
            }
            await model.perform(command)
            XCTAssertEqual(model.list.filters, [filter])
            await model.perform(command)
            XCTAssertEqual(model.list.filters, [])
        }
        XCTAssertNil(QuickFilter.switched(by: .archive))
        XCTAssertEqual(
            QuickFilter.allCases.map(\.command.title),
            ["Show Unread Only", "Show Starred Only", "Show Mail with Attachments Only"])
    }

    /// The toolbar shows the filter buttons with the mailbox's title, not with a mail tab's subject.
    func testToolbarButtonsShowWithTheMailboxTitleOnly() async throws {
        let model: AppModel = await makeModel(try makeService())
        XCTAssertTrue(model.showsQuickFilterButtons)
        let row: UInt64 = try XCTUnwrap(model.list.rows.first?.id)
        await model.openInNewTab(row)
        XCTAssertNotNil(model.tabs.active)
        XCTAssertTrue(model.showsQuickFilters)
        XCTAssertFalse(model.showsQuickFilterButtons)
        model.tabs.selectMailbox()
        XCTAssertTrue(model.showsQuickFilterButtons)
        await model.selectMailbox(12)
        XCTAssertFalse(model.showsQuickFilterButtons)
    }

    /// The buttons' texts and icons, and the line shown when nothing passes.
    func testButtonTextsAndEmptyLines() {
        XCTAssertEqual(QuickFilter.allCases.map(\.icon), [.mail, .star, .paperclip])
        XCTAssertEqual(QuickFilter.allCases.map(\.icon), QuickFilter.allCases.map(\.command.icon))
        XCTAssertEqual(QuickFilter.allCases.map(\.title), ["Unread", "Starred", "Attachments"])
        XCTAssertEqual(QuickFilter.allCases.map(\.caption), ["Unread", "Starred", "Files"])
        XCTAssertEqual(QuickFilter.emptyTitle([.unread]), "No unread mail")
        XCTAssertEqual(QuickFilter.emptyTitle([.starred]), "No starred mail")
        XCTAssertEqual(QuickFilter.emptyTitle([.attachments]), "No mail with attachments")
        XCTAssertEqual(QuickFilter.emptyTitle([.unread, .attachments]), "No matching mail")
        XCTAssertEqual(
            QuickFilter.core([.unread, .attachments]), ListFilter(unread: true, starred: false, attachments: true))
    }
}
