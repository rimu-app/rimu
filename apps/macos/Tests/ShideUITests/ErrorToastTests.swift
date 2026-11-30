import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// The designed failure states: the Error toast (component 133:200) when a
/// sender rule or a forward fails, and the Danger banner when removing a
/// sender fails; each Retry repeats the same change.
@MainActor
final class ErrorToastTests: XCTestCase {
    /// One account with one inbox message from a sender with remote images.
    ///
    /// - Returns: The fake and the model, the message open.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setRemote(images: 2, trackers: 0, sender: "hello@a.example", for: 1)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        await model.open(1)
        return (service, model)
    }

    /// The remote content state of the reader's only message.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: The state, or `nil` before the body renders.
    private func remote(_ reader: ReaderModel) -> RemoteLoading? {
        guard case .loaded(let body) = reader.state.messages.first?.body else {
            return nil
        }
        return body.remote
    }

    /// "Always for this sender" fails: the note stays as it was and the toast
    /// says "Couldn't save the rule"; Retry repeats it and the toast goes.
    func testRuleNotSaved() async {
        let (service, model) = await makeApp()
        service.failRemoteSender(with: ShideError.Storage(message: "locked"))

        await model.remoteContent(.alwaysForSender, messageID: 1, in: model.reader)

        XCTAssertEqual(remote(model.reader), .blocked, "the note keeps its state")
        XCTAssertEqual(model.errorToast, .ruleNotSaved)
        XCTAssertEqual(model.errorToast?.message, "Couldn't save the rule")
        XCTAssertEqual(model.errorToast?.action, "Retry")
        XCTAssertNil(model.notice)

        service.failRemoteSender(with: nil)
        await model.retryErrorToast()

        XCTAssertNil(model.errorToast)
        XCTAssertEqual(remote(model.reader), .alwaysForSender)
    }

    /// Removing a sender in Settings fails: "Couldn't remove <address>" under
    /// the title, the list unchanged; Retry removes it and offers undo.
    func testSenderRemovalFailed() async throws {
        let (service, model) = await makeApp()
        try service.setRemoteSender(address: "hello@a.example", always: true)
        await model.remoteSenders.load()
        service.failRemoteSender(with: ShideError.Storage(message: "locked"))

        await model.removeRemoteSender("hello@a.example")

        XCTAssertEqual(model.remoteSenders.addresses, ["hello@a.example"])
        XCTAssertEqual(model.remoteSenders.removalFailure, "hello@a.example")
        let banner: BannerContent? = model.remoteSenders.removalFailureBanner
        XCTAssertEqual(banner, BannerContent(kind: .danger, title: "Couldn't remove hello@a.example", detail: "Nothing was changed.", action: "Retry"))
        XCTAssertNil(model.undo.offer)
        XCTAssertNil(model.notice)

        service.failRemoteSender(with: nil)
        await model.retryRemoteSenderRemoval()

        XCTAssertNil(model.remoteSenders.removalFailure)
        XCTAssertEqual(model.remoteSenders.addresses, [])
        XCTAssertEqual(model.undo.offer?.label, "Removed hello@a.example")
    }

    /// A forward that cannot start: "Couldn't start forwarding"; Retry opens it.
    func testForwardNotStarted() async throws {
        let (service, model) = await makeApp()
        service.failForward(with: ShideError.Storage(message: "locked"))

        await model.perform(.forward)

        XCTAssertEqual(model.errorToast, .forwardNotStarted)
        XCTAssertEqual(model.errorToast?.message, "Couldn't start forwarding")
        XCTAssertTrue(model.compose.models.isEmpty)
        XCTAssertNil(model.notice)

        service.failForward(with: nil)
        await model.retryErrorToast()

        XCTAssertNil(model.errorToast)
        XCTAssertEqual(model.reader.quickReply?.mode, .forward, "Retry opens the forward in the quick-reply box")
        XCTAssertTrue(model.compose.models.isEmpty)
    }

    /// The error toast stays until Retry works or another toast replaces it.
    func testNextToastReplacesIt() async {
        let (service, model) = await makeApp()
        service.failForward(with: ShideError.Storage(message: "locked"))
        await model.perform(.forward)
        XCTAssertNotNil(model.errorToast)

        await model.perform(.archive)

        XCTAssertNil(model.errorToast)
        XCTAssertNotNil(model.undo.offer)
    }
}
