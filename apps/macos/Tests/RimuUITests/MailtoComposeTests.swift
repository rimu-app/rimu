import XCTest

@testable import RimuUI

/// A `mailto:` link opens a compose window with what it names.
@MainActor
final class MailtoComposeTests: XCTestCase {
    /// Build a model over a fake.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model with the initial state loaded.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        return model
    }

    /// The link's fields fill the draft, above the account's signature.
    func testALinkFillsANewMessage() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: "Me")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let model: AppModel = await makeModel(service)

        let link: MailtoLink = try XCTUnwrap(
            MailtoLink.parse("mailto:anna@example.com,ben@example.com?cc=carl@example.com&bcc=dora@example.com&subject=Plans&body=Line%201%0D%0ALine%202"))
        model.compose(mailto: link)

        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertEqual(compose.draft.accountID, 1)
        XCTAssertEqual(compose.draft.to, "anna@example.com, ben@example.com")
        XCTAssertEqual(compose.draft.cc, "carl@example.com")
        XCTAssertEqual(compose.draft.bcc, "dora@example.com")
        XCTAssertEqual(compose.draft.subject, "Plans")
        XCTAssertEqual(compose.draft.markdown, "Line 1\nLine 2\n\n-- \nMe")
        XCTAssertTrue(compose.showsCc && compose.showsBcc)
        XCTAssertTrue(compose.draft.attachments.isEmpty)
        XCTAssertEqual(model.compose.pendingOpen, [compose.id], "its window is asked for")
    }

    /// Without an account the link waits and opens once one is added.
    func testALinkWaitsForTheFirstAccount() async throws {
        let service: FakeMailService = FakeMailService()
        let model: AppModel = await makeModel(service)
        model.compose(mailto: MailtoLink(to: ["anna@example.com"], subject: "Hi"))
        XCTAssertTrue(model.compose.models.isEmpty)
        model.openPendingMailtoLinks()
        XCTAssertTrue(model.compose.models.isEmpty, "still no account")

        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        await model.accountAdded(1, fixed: false)
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertEqual(compose.draft.to, "anna@example.com")
        XCTAssertEqual(compose.draft.subject, "Hi")
        model.openPendingMailtoLinks()
        XCTAssertEqual(model.compose.models.count, 1, "opened once")
    }

    /// The app delegate keeps a link until the app is ready, and ignores other URLs.
    func testTheAppDelegateKeepsALinkUntilTheAppIsReady() throws {
        let before: (@MainActor (MailtoLink) -> Void)? = RimuAppDelegate.openMailtoLink
        defer { RimuAppDelegate.openMailtoLink = before }
        RimuAppDelegate.openMailtoLink = nil

        XCTAssertFalse(RimuAppDelegate.open(try XCTUnwrap(URL(string: "https://example.com/"))))
        XCTAssertFalse(RimuAppDelegate.open(URL(fileURLWithPath: "/etc/passwd")))
        XCTAssertTrue(RimuAppDelegate.open(try XCTUnwrap(URL(string: "mailto:anna@example.com?subject=Hi"))))

        var opened: [MailtoLink] = []
        RimuAppDelegate.openMailtoLink = { opened.append($0) }
        XCTAssertEqual(opened, [MailtoLink(to: ["anna@example.com"], subject: "Hi")])
        RimuAppDelegate.open(MailtoLink(to: ["ben@example.com"]))
        XCTAssertEqual(opened.count, 2)
    }

    /// A link clicked in a message is composed in Rimu; web links go to the system.
    func testClickedLinksGoToComposeOrTheSystem() throws {
        let mail: URL = try XCTUnwrap(URL(string: "mailto:anna@example.com?subject=Hi"))
        XCTAssertEqual(ExternalLinks.target(of: mail), .compose(MailtoLink(to: ["anna@example.com"], subject: "Hi")))
        let web: URL = try XCTUnwrap(URL(string: "https://example.com/a?b=c"))
        XCTAssertEqual(ExternalLinks.target(of: web), .system(web))
    }
}
