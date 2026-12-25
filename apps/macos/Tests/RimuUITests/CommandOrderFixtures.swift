import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Records what is printed, and what is to be saved; nothing is.
@MainActor
final class RecordingDesk: MailPrinting, MessageSavePanel, AttachmentFolderPanel {
    /// The messages printed, a list for each job.
    private(set) var printed: [[UInt64]] = []
    /// The file names offered.
    private(set) var saved: [String] = []
    /// How often a folder was asked for.
    private(set) var folders: Int = 0

    /// Record a job.
    ///
    /// - Parameters:
    ///   - job: The job.
    ///   - loader: Unused.
    /// - Returns: `true`: it was printed.
    func print(_ job: PrintJob, loader: @escaping CIDSchemeHandler.Loader) async -> Bool {
        printed.append(job.messageIDs)
        return true
    }

    /// Record a name.
    ///
    /// - Parameter suggestedName: The file name offered.
    /// - Returns: `nil`: cancelled.
    func destination(suggestedName: String) async -> URL? {
        saved.append(suggestedName)
        return nil
    }

    /// Count a question for a folder.
    ///
    /// - Parameter start: The folder it opens in.
    /// - Returns: `nil`: cancelled.
    func folder(startingIn start: URL) async -> URL? {
        folders += 1
        return nil
    }
}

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
    ///   - desk: What prints and asks where to save.
    /// - Returns: The fake and the model.
    static func makeApp(
        sleeper: ManualSleeper = ManualSleeper(), followUp: Duration = .seconds(3600), themes: URL? = nil,
        desk: RecordingDesk = RecordingDesk()
    ) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 12, accountID: 1, name: "Trash", kind: .trash)
        service.addMessages([7, 8, 9], to: 10, read: true)
        service.addMessages([21, 22], to: 11, read: true)
        service.addMessages([31, 32], to: 12, read: true)
        for id: UInt64 in [7, 8, 9, 21, 22, 31, 32] {
            // As the core writes it, or it is not printed.
            service.setDocument(
                "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n"
                    + "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; "
                    + "style-src 'unsafe-inline'; img-src data: rimu-cid:\">\n"
                    + "<style id=\"rimu-base\">img{max-width:100%}</style>\n</head>\n<body>\n<p>Body \(id)</p>\n"
                    + "</body>\n</html>\n", for: id)
        }
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(
                dataDirectory: FileManager.default.temporaryDirectory, writer: { _, _, _ in }, remover: { _, _ in },
                keychain: { _, _ in "pw" }),
            searchDebounce: .zero, undo: UndoModel(window: .seconds(60)), sendSyncDelay: followUp,
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, printer: desk, savePanel: desk, folderPanel: desk),
            themesFolder: themes, deliverySleep: { try await sleeper.sleep($0) })
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(7)
        return (service, model)
    }
}
