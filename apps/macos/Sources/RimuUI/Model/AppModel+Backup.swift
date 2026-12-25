import Foundation
import RimuCore

/// Backup in Settings › General: export, import and what follows an import
/// (everything it may have added is read again, its accounts are signed in
/// to), and the banner about messages held in the Outbox.
extension AppModel {
    /// Read when the newest automatic backup was made (the Backup row came on screen).
    public func refreshLastBackup() async {
        guard !backup.pinsLastBackup else {
            return
        }
        let service: MailService = self.service
        backup.lastBackup = await Background.value { service.lastAutomaticBackup() }
    }

    /// "Export…": ask where, then write the backup there.
    ///
    /// - Parameter panels: Asks for the place.
    public func exportBackup(panels: BackupPanels) async {
        guard !backup.isBusy else {
            return
        }
        backup.isBusy = true
        defer { backup.isBusy = false }
        clearBackupBanners()
        guard let url = await panels.chooseSaveLocation(BackupText.exportFileName(on: environment.now())) else {
            return
        }
        let service: MailService = self.service
        do {
            let contents: BackupContents = try await Background.run { try service.exportBackup(to: url.path) }
            showOmission(BackupText.exportBanner(for: contents))
        } catch {
            failBackup("Couldn't export the backup", error)
        }
    }

    /// "Import…": ask for a file, look into it and open the dialog that
    /// says what it holds.
    ///
    /// - Parameter panels: Asks for the file.
    public func chooseBackupToImport(panels: BackupPanels) async {
        guard !backup.isBusy else {
            return
        }
        backup.isBusy = true
        defer { backup.isBusy = false }
        clearBackupBanners()
        guard let url = await panels.chooseFile() else {
            return
        }
        let service: MailService = self.service
        do {
            let contents: BackupContents = try await Background.run { try service.backupContents(of: url.path) }
            backup.importRequest = BackupImportRequest(url: url, contents: contents)
        } catch {
            failBackup("Couldn't read \(url.lastPathComponent)", error)
        }
    }

    /// Cancel in the import dialog: nothing is imported.
    public func cancelBackupImport() {
        backup.importRequest = nil
    }

    /// Import in the dialog: close it, add what the file holds, show it
    /// everywhere, then ask the user to sign in to the accounts it added.
    public func confirmBackupImport() async {
        guard let request = backup.importRequest, !backup.isBusy else {
            return
        }
        backup.importRequest = nil
        backup.isBusy = true
        defer { backup.isBusy = false }
        let service: MailService = self.service
        let result: ImportResult
        do {
            result = try await Background.run { try service.importBackup(from: request.url.path) }
        } catch {
            failBackup("Couldn't import the backup", error)
            return
        }
        backup.heldMessages += Int(result.added.outbox)
        for account in result.accountsToSignIn {
            backup.proposedServers[account.accountId] = account.servers
        }
        await showImported()
        showOmission(BackupText.lossBanner(for: result.lost))
        backup.signInQueue = result.accountsToSignIn.map(\.accountId)
        signInToNextImportedAccount()
    }

    /// The General pane was left, or an export or import starts: what the
    /// last one said is not shown again.
    public func clearBackupBanners() {
        backup.failure = nil
        backup.omission = nil
    }

    // MARK: Accounts of an import

    /// Open the sign-in form of the next account an import added, if one is left.
    func signInToNextImportedAccount() {
        while !backup.signInQueue.isEmpty {
            let next: Int64 = backup.signInQueue.removeFirst()
            if sidebar.accounts.contains(where: { $0.id == next }) {
                beginSignInFix(for: next)
                return
            }
        }
    }

    /// The sign-in window closed. After an account was signed in to, the
    /// next imported one follows; closing it without signing in ends the
    /// round (the rest wait in Settings › Accounts, "Sign in again").
    ///
    /// - Parameter closed: The window's model.
    func continueImportedSignIns(after closed: OnboardingModel?) {
        guard case .added? = closed?.phase else {
            backup.signInQueue = []
            return
        }
        guard !backup.signInQueue.isEmpty else {
            return
        }
        // Once the window is gone, so that it opens anew for the next account.
        Task { [weak self] in self?.signInToNextImportedAccount() }
    }

    // MARK: Messages held in the Outbox

    /// The banner over the list while messages that came back wait in the
    /// Outbox and it has not been shown since; `nil` otherwise.
    public var heldMessagesBanner: BannerContent? {
        let count: Int = min(backup.heldMessages, outbox.failedEntries.count)
        guard count > 0, sidebar.selection != .outbox else {
            return nil
        }
        return BackupText.heldBanner(count: count)
    }

    /// "Show" on the banner: open the Outbox. The banner does not come back.
    ///
    /// - Returns: The task that shows it.
    @discardableResult
    func startShowingHeldMessages() -> Task<Void, Never> {
        startSelecting(.outbox)
    }

    // MARK: Helpers

    /// Read again everything an import may have added to.
    private func showImported() async {
        await sidebar.load()
        await savedSearches.load()
        await templates.load()
        await rules.load()
        await blockedSenders.load()
        await unsubscribe.load()
        await remoteSenders.load()
        // New accounts have key stores nobody has read yet.
        await rereadCredentials()
        await outbox.refresh()
        await refreshDrafts()
        await openLeftDrafts()
        await refreshLastBackup()
        if sidebar.selection == nil, !list.isSearch, let selection = sidebar.defaultSelection {
            await select(selection, revealsMailboxTab: false)
        } else {
            await refreshAfterChange()
        }
        await armDueTimer()
        refreshBadge()
    }

    /// Show what an export or an import left out at the top of the General
    /// pane, and say it.
    ///
    /// - Parameter banner: The banner; `nil` when nothing was left out.
    private func showOmission(_ banner: BannerContent?) {
        backup.omission = banner
        if let banner {
            Announcer.say("\(banner.title). \(banner.detail)")
        }
    }

    /// Show a failure at the top of the General pane, and say it.
    ///
    /// - Parameters:
    ///   - title: What did not happen.
    ///   - error: Why.
    private func failBackup(_ title: String, _ error: Error) {
        let banner: BannerContent = BannerContent(
            kind: .danger, title: title, detail: BackupFailure.reason(of: error), action: "")
        backup.failure = banner
        Announcer.say("\(banner.title). \(banner.detail)")
    }
}

extension AccountToSignIn {
    /// The servers the file names, for the form; `nil` when it names no
    /// complete pair, so that they are guessed from the address.
    var servers: ServerInfo? {
        guard !imapHost.isEmpty, !smtpHost.isEmpty, imapPort > 0, smtpPort > 0 else {
            return nil
        }
        return ServerInfo(
            imapHost: imapHost, imapPort: imapPort, smtpHost: smtpHost, smtpPort: smtpPort, imapSecurity: imapSecurity)
    }
}
