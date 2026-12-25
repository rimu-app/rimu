import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The app the tests of commands given in quick succession use.
@MainActor
enum CommandOrderFixtures {
    /// An account with 7, 8 and 9 in its Inbox (10), 21 and 22 in its Archive
    /// (11), 31 and 32 in its Trash (12). The Inbox is shown and 7 is open.
    ///
    /// - Parameters:
    ///   - sleeper: The delivery timer's sleep, which the test ends.
    ///   - followUp: What a send's follow-up waits (`AppModel.sendSyncDelay`).
    ///   - themes: Where imported themes are kept; `nil` for a fresh folder.
    /// - Returns: The fake and the model.
    static func makeApp(
        sleeper: ManualSleeper = ManualSleeper(), followUp: Duration = .seconds(3600), themes: URL? = nil
    ) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 12, accountID: 1, name: "Trash", kind: .trash)
        service.addMessages([7, 8, 9], to: 10, read: true)
        service.addMessages([21, 22], to: 11, read: true)
        service.addMessages([31, 32], to: 12, read: true)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(
                dataDirectory: FileManager.default.temporaryDirectory, writer: { _, _, _ in }, remover: { _, _ in },
                keychain: { _, _ in "pw" }),
            searchDebounce: .zero, undo: UndoModel(window: .seconds(60)), sendSyncDelay: followUp,
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}),
            themesFolder: themes, deliverySleep: { try await sleeper.sleep($0) })
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(7)
        return (service, model)
    }
}
