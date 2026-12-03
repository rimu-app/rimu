import Foundation
import KitteCore
import XCTest

@testable import KitteUI

/// Failure notices of message actions name the action as a command
/// ("Archive failed: …"), not as the done-state label ("Archived").
@MainActor
final class ActionFailureTests: XCTestCase {
    /// Each action's failure notice, with an open conversation and failing actions.
    func testFailureWording() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2], to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero)
        await model.loadInitialState()
        await model.open(1)
        service.failActions(with: KitteError.Invalid(message: "the account has no archive mailbox"))
        let cases: [(MailCommand, String)] = [
            (.archive, "Archive failed: the account has no archive mailbox"),
            (.trash, "Move to Trash failed: the account has no archive mailbox"),
            (.toggleStar, "Star failed: the account has no archive mailbox"),
            (.markUnread, "Mark as Unread failed: the account has no archive mailbox"),
            (.markRead, "Mark as Read failed: the account has no archive mailbox"),
        ]
        for (command, expected) in cases {
            model.notice = nil
            await model.perform(command)
            XCTAssertEqual(model.notice, expected, "\(command)")
        }
    }
}
