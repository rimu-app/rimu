import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Shared fixtures for the quick-reply state tests.
@MainActor
enum QuickReplyFixtures {
    /// A fake with one account (signature "Gleb") and one read conversation
    /// (thread 100) of messages 1...3 (1 is the newest) in its inbox (10).
    ///
    /// - Returns: The fake.
    static func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: "Gleb")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        return service
    }

    /// A model over the fake with the conversation open.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - autosaveDelay: The delay before an edit is saved.
    ///   - isAppActive: Whether the app is in front.
    /// - Returns: The model.
    static func makeModel(
        _ service: FakeMailService, autosaveDelay: Duration = .seconds(3600), isAppActive: Bool = false
    ) async -> AppModel {
        let model: AppModel = makeUnloadedModel(service, autosaveDelay: autosaveDelay, isAppActive: isAppActive)
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(1)
        return model
    }

    /// A model over a fake as it is when the app has just started, before
    /// `loadInitialState`.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - autosaveDelay: The pause after an edit before autosave.
    ///   - isAppActive: Whether the app is in front.
    ///   - searchDebounce: The pause between typing and searching.
    ///   - password: The password saved for every account, if any.
    /// - Returns: The model.
    static func makeUnloadedModel(
        _ service: FakeMailService, autosaveDelay: Duration = .seconds(3600), isAppActive: Bool = false,
        searchDebounce: Duration = .zero, password: String? = nil
    ) -> AppModel {
        AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in password }),
            searchDebounce: searchDebounce,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(3600),
            previewDebounce: .zero,
            suggestionDebounce: .zero,
            autosaveDelay: autosaveDelay,
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { isAppActive }, activateApp: {})
        )
    }

    /// Wait for a condition on the main actor, up to ten seconds.
    ///
    /// - Parameter condition: The condition.
    static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline: ContinuousClock.Instant = .now + .seconds(10)
        while !condition(), .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}
