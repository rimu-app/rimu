import RimuCore
import XCTest

@testable import RimuUI

/// Where a test opens a conversation.
enum OpeningPlace: CaseIterable {
    /// The mailbox tab's reading pane.
    case pane
    /// A mail tab.
    case tab
    /// A window of its own.
    case window
}

/// A conversation spread over mailboxes, and the ways to open it.
extension QuickReplyFixtures {
    /// Put a message into the conversation (thread 100) in the Inbox (10)
    /// as its newest.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - read: Whether it is read.
    ///   - service: The fake.
    static func add(_ id: UInt64, read: Bool, to service: FakeMailService) {
        service.addMessages([id], to: 10, read: read)
        service.setThread([id], threadId: 100)
        service.updateMessage(id) { $0.date = 1_000 + Int64(id) }
    }

    /// A fake with messages 1 and 2 of one conversation in the Inbox (10),
    /// message 2 newest, and with a Trash (20), a Junk (21) and an Archive
    /// (30), and a model that shows the Inbox.
    ///
    /// - Parameter isAppActive: Whether the app is in front.
    /// - Returns: The fake and the model.
    static func makeMailboxes(isAppActive: Bool = false) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = makeMailboxService()
        let model: AppModel = await makeModel(service, isAppActive: isAppActive)
        await model.selectMailbox(10)
        return (service, model)
    }

    /// The fake of `makeMailboxes`, for a test that starts the model itself.
    ///
    /// - Returns: The fake.
    static func makeMailboxService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: "Gleb")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 20, accountID: 1, name: "Trash", kind: .trash)
        service.addMailbox(id: 21, accountID: 1, name: "Junk", kind: .junk)
        service.addMailbox(id: 30, accountID: 1, name: "Archive", kind: .archive)
        add(1, read: true, to: service)
        add(2, read: true, to: service)
        service.putFirst(2, in: 10)
        return service
    }

    /// Open a list row as a click, Shift+O or a double-click does.
    ///
    /// - Parameters:
    ///   - id: The row.
    ///   - place: Where.
    ///   - model: The model.
    /// - Returns: The reader that shows it.
    static func open(_ id: UInt64, in place: OpeningPlace, of model: AppModel) async throws -> ReaderModel {
        switch place {
        case .pane:
            await model.open(id)
        case .tab:
            await model.openInNewTab(id)
            XCTAssertEqual(model.tabs.tabs.count, 1)
        case .window:
            await model.openInWindow(id)
            XCTAssertEqual(model.messageWindows.windows.count, 1)
            model.messageWindows.focus(try XCTUnwrap(model.messageWindows.windows.first).id)
        }
        return model.activeReader
    }
}
