import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Export and import in Settings › General over a fake core: the panels, the
/// dialog, the failures, what is read again after an import, the banner
/// about held messages, and signing in to the accounts an import added.
@MainActor
final class BackupFlowTests: XCTestCase {
    /// The servers an imported file names.
    private let fromFile: AccountToSignIn = AccountToSignIn(
        accountId: 2, email: "new@example.org", imapHost: "mail.example.org", imapPort: 993, imapSecurity: .tls,
        smtpHost: "out.example.org", smtpPort: 587)

    /// A model over a fake with account 1 and its inbox, started.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(
                dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
                writer: { _, _, _ in }, keychain: { _, _ in "saved" }))
        await model.loadInitialState()
        return (service, model)
    }

    /// Panels that answer without showing anything.
    ///
    /// - Parameter path: The chosen file; `nil` for Cancel.
    /// - Returns: The panels.
    private func panels(_ path: String?) -> BackupPanels {
        let url: URL? = path.map { URL(fileURLWithPath: $0) }
        return BackupPanels(chooseFile: { url }, chooseSaveLocation: { _ in url })
    }

    /// Choose a file and confirm the dialog.
    ///
    /// - Parameter model: The window model.
    private func importFile(_ model: AppModel) async {
        await model.chooseBackupToImport(panels: panels("/b.rimubackup"))
        await model.confirmBackupImport()
    }

    /// Export suggests a name and writes to the chosen place; Cancel writes nothing.
    func testExport() async {
        let (service, model) = await makeApp()
        var suggested: String?
        await model.exportBackup(
            panels: BackupPanels(
                chooseFile: { nil },
                chooseSaveLocation: {
                    suggested = $0
                    return URL(fileURLWithPath: "/mine.rimubackup")
                }))
        XCTAssertEqual(suggested, BackupText.exportFileName(on: Date()))
        XCTAssertEqual(service.backupStore.calls, ["export /mine.rimubackup"])
        await model.exportBackup(panels: panels(nil))
        XCTAssertEqual(service.backupStore.calls.count, 1)
        XCTAssertNil(model.backup.failure)
        XCTAssertFalse(model.backup.isBusy)
    }

    /// A failure shows in the pane until the next attempt or until the pane is left.
    func testFailures() async {
        let (service, model) = await makeApp()
        service.backupStore.fail(with: .DiskFull(message: "x"))
        await model.exportBackup(panels: panels("/mine.rimubackup"))
        XCTAssertEqual(
            model.backup.failure,
            BannerContent(kind: .danger, title: "Couldn't export the backup", detail: "Not enough disk space.", action: ""))
        service.backupStore.fail(with: .NotABackup(message: "x"))
        await model.chooseBackupToImport(panels: panels("/other.rimubackup"))
        XCTAssertEqual(model.backup.failure?.title, "Couldn't read other.rimubackup")
        XCTAssertEqual(model.backup.failure?.detail, "It isn't a Rimu backup.")
        XCTAssertNil(model.backup.importRequest, "no dialog for a file that cannot be used")
        service.backupStore.fail(with: nil)
        await model.chooseBackupToImport(panels: panels("/b.rimubackup"))
        XCTAssertNil(model.backup.failure)
        service.backupStore.fail(with: .DatabaseDamaged(message: "x"))
        await model.confirmBackupImport()
        XCTAssertEqual(model.backup.failure?.title, "Couldn't import the backup")
        XCTAssertFalse(model.backup.isBusy)
        model.clearBackupBanners()
        XCTAssertNil(model.backup.failure)
    }

    /// An export that left files out says so in the pane until it is left; a complete one says nothing.
    func testAnExportWithoutSomeFiles() async {
        let (service, model) = await makeApp()
        service.backupStore.setContents(FakeBackupStore.contents(omittedFiles: [OmittedFile(name: "tour.mov", reason: .tooLarge)]))
        await model.exportBackup(panels: panels("/mine.rimubackup"))
        XCTAssertEqual(model.backup.omission?.title, "Backup saved without 1 file")
        XCTAssertEqual(model.backup.omission?.detail, "Larger than 100 MB: tour.mov")
        XCTAssertNil(model.backup.failure)
        model.clearBackupBanners()
        XCTAssertNil(model.backup.omission)
        service.backupStore.setContents(FakeBackupStore.contents())
        await model.exportBackup(panels: panels("/mine.rimubackup"))
        XCTAssertNil(model.backup.omission)
    }

    /// An import that could not put everything back says so, until the next attempt.
    func testAnImportThatLostAMessage() async {
        let (service, model) = await makeApp()
        service.backupStore.onImport(FakeBackupStore.result(lost: BackupLosses(outgoingMessages: 1)))
        await importFile(model)
        XCTAssertEqual(
            model.backup.omission,
            BannerContent(
                kind: .info, title: "1 unsent message could not be restored", detail: "Its file is missing from the backup.",
                action: ""))
        service.backupStore.onImport(FakeBackupStore.result())
        await importFile(model)
        XCTAssertNil(model.backup.omission)
    }

    /// Nothing is imported before the dialog is confirmed.
    func testCancelImportsNothing() async {
        let (service, model) = await makeApp()
        await model.chooseBackupToImport(panels: panels("/b.rimubackup"))
        XCTAssertEqual(model.backup.importRequest?.url.path, "/b.rimubackup")
        model.cancelBackupImport()
        XCTAssertNil(model.backup.importRequest)
        await model.confirmBackupImport()
        XCTAssertEqual(service.backupStore.calls, ["look /b.rimubackup"])
    }

    /// What an import added shows without a restart, the Backup row too.
    func testImportIsShown() async throws {
        let (service, model) = await makeApp()
        XCTAssertTrue(model.templates.templates.isEmpty)
        let backedUp: Date = Date(timeIntervalSince1970: 1_798_156_800)
        service.backupStore.onImport(FakeBackupStore.result()) {
            _ = try? service.saveTemplate(id: nil, name: "Thanks", subject: "", markdown: "Many thanks", files: [])
            service.addAccount(id: 2, email: "new@example.org", canSync: false)
            service.backupStore.setLastBackup(backedUp)
        }
        await importFile(model)
        XCTAssertEqual(service.backupStore.calls, ["look /b.rimubackup", "import /b.rimubackup"])
        XCTAssertNil(model.backup.importRequest)
        XCTAssertEqual(model.templates.templates.map(\.name), ["Thanks"])
        XCTAssertEqual(model.sidebar.accounts.map(\.id), [1, 2])
        XCTAssertEqual(model.backup.lastBackup, backedUp)
        XCTAssertNil(model.heldMessagesBanner)
        XCTAssertNil(model.onboarding, "no account to sign in to")
    }

    /// Icons and shapes are settings of the app, not in a backup: an import
    /// leaves the ones here alone, and an account it adds starts with an icon.
    func testImportKeepsIconsAndShapes() async {
        let (service, model) = await makeApp()
        AccountIconStore.shared.choose(AccountShapeKind.diamond, for: 1)
        service.backupStore.onImport(FakeBackupStore.result()) {
            service.addAccount(id: 2, email: "new@example.org", canSync: false)
        }
        await importFile(model)
        XCTAssertEqual(AccountIconStore.shared.mark(for: 1), .shape(AccountShape(kind: .diamond, color: .blue)))
        XCTAssertEqual(AccountIconStore.shared.mark(for: 2), .icon(.user))
    }

    /// Messages an import put into the Outbox are announced over the list
    /// until the Outbox is shown.
    func testHeldMessages() async {
        let (service, model) = await makeApp()
        service.backupStore.onImport(FakeBackupStore.result(added: FakeBackupStore.counts(outbox: 2))) {
            for id: Int64 in [30, 31] {
                service.addOutboxEntry(
                    id: id, accountID: 1, subject: "Plan", to: [Person(name: nil, email: "a@example.com")], status: .failed,
                    error: "May have been delivered; check Sent before retrying.")
            }
        }
        await importFile(model)
        XCTAssertEqual(model.heldMessagesBanner?.title, "2 unsent messages are in the Outbox")
        await model.startShowingHeldMessages().value
        XCTAssertEqual(model.sidebar.selection, .outbox)
        XCTAssertNil(model.heldMessagesBanner)
        await model.selectMailbox(10)
        XCTAssertNil(model.heldMessagesBanner, "it does not come back")
    }

    /// The form of an imported account has the file's servers for the user
    /// to check, and nothing is sent before a password is typed.
    func testSignInFormOfAnImportedAccount() async throws {
        let (service, model) = await makeApp()
        service.backupStore.onImport(FakeBackupStore.result(accounts: [fromFile])) {
            service.addAccount(id: 2, email: "new@example.org", canSync: false, displayName: "New")
        }
        await importFile(model)
        let form: OnboardingModel = try XCTUnwrap(model.onboarding)
        await form.hostingTask?.value
        await form.guessTask?.value
        XCTAssertTrue(model.wantsOnboardingWindow)
        XCTAssertEqual(form.fixingAccountID, 2)
        XCTAssertEqual(form.step, .form)
        XCTAssertEqual(form.title, "Sign in again")
        XCTAssertEqual(form.subtitle, "New · new@example.org", "no password was refused")
        XCTAssertEqual(form.imapHost, "mail.example.org")
        XCTAssertEqual(form.smtpPort, "587")
        XCTAssertFalse(form.keepsSavedPassword, "a password saved for the address is not used by itself")
        XCTAssertFalse(form.canConnect)
        await form.connect()
        XCTAssertFalse(service.calls.contains("checkLogin"))
        form.password = "typed"
        let added: Int64? = await form.connect()
        XCTAssertEqual(added, 2)
        XCTAssertEqual(service.addedServers.last?.imapHost, "mail.example.org")
        XCTAssertNil(model.backup.proposedServers[2], "used once")
        XCTAssertEqual(model.firstSync?.accountID, 2, "it starts like a new account")
    }

    /// Gmail's servers are always its own, whatever else the file names.
    func testGmailAccountGetsGmailsForm() async throws {
        let (_, model) = await makeApp()
        let account: AccountInfo = AccountInfo(
            id: 5, email: "me@gmail.com", username: "", displayName: "", signature: "", canSync: false, auth: .password,
            usesLabels: false, addresses: [])
        model.backup.proposedServers[5] = ServerInfo(
            imapHost: "imap.gmail.com", imapPort: 993, smtpHost: "smtp.evil.example", smtpPort: 465)
        model.beginSignInFix(account: account)
        XCTAssertEqual(model.onboarding?.usesGmailGuide, true)
    }

    /// After one imported account was signed in to, the next one's form
    /// opens; closing a form without signing in ends the round.
    func testAccountsAreSignedInToOneAfterAnother() async throws {
        let (service, model) = await makeApp()
        var accounts: [AccountToSignIn] = [fromFile, fromFile, fromFile]
        accounts[1].accountId = 3
        accounts[2].accountId = 4
        service.backupStore.onImport(FakeBackupStore.result(accounts: accounts)) {
            for id: Int64 in 2...4 {
                service.addAccount(id: id, email: "new\(id)@example.org", canSync: false)
            }
        }
        await importFile(model)
        let first: OnboardingModel = try XCTUnwrap(model.onboarding)
        XCTAssertEqual(first.fixingAccountID, 2)
        first.password = "typed"
        await first.connect()
        model.onboardingWindowOpened()
        model.onboardingClosed()
        for _ in 0..<100 where model.onboarding == nil {
            await Task.yield()
        }
        XCTAssertEqual(model.onboarding?.fixingAccountID, 3)
        XCTAssertTrue(model.wantsOnboardingWindow)
        model.onboardingClosed()
        for _ in 0..<100 {
            await Task.yield()
        }
        XCTAssertNil(model.onboarding, "closed without signing in")
        model.beginSignInFix(for: 4)
        XCTAssertEqual(model.onboarding?.imapHost, "mail.example.org", "the servers stay for Sign in again")
    }
}
