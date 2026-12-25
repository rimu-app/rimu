import Foundation
import RimuCore

/// The first sync of a newly added account.
public struct FirstSyncState: Equatable, Sendable {
    /// The account.
    public let accountID: Int64
    /// Its name for "Downloading Work, newest first".
    public let accountName: String
    /// Whether the first sync round finished.
    public var isDone: Bool
}

/// Live updates, onboarding and quitting: the main window model's side of
/// background events.
extension AppModel {
    // MARK: Events

    /// Install the core observer (off the main thread); events arrive on the main actor.
    func installObserver() async {
        let relay: CoreEventRelay = CoreEventRelay { [weak self] event in
            guard let self else {
                return
            }
            Task { await self.handle(event) }
        }
        eventRelay = relay
        let service: MailService = self.service
        _ = try? await Background.run { service.setObserver(observer: relay) }
    }

    /// React to a core event: record push state; on new or changed mail,
    /// refresh the list, counts and open conversation in place; on a
    /// reconnect, continue a paused sync; after the rules ran on live mail,
    /// log what they did and deliver what they queued.
    ///
    /// - Parameter event: The event.
    public func handle(_ event: CoreEvent) async {
        // An account being removed (or removed) reports nothing any more.
        guard !sync.isRemoving(event.accountID) else {
            return
        }
        let reconnected: Bool = Self.isReconnect(event, states: push.states)
        push.record(event)
        await logEvent(event)
        switch event {
        case .mailChanged(let accountID, let newMessages):
            await refreshLive()
            await notifyNewMail(accountID: accountID, newMessages: newMessages)
            resumePausedSync(ifReconnected: reconnected)
        case .pushConnected:
            resumePausedSync(ifReconnected: reconnected)
        case .syncProgress(let accountID, let mailbox, let done, let total):
            // Progress never notifies: a first sync of a big mailbox must stay silent.
            sync.progress.record(accountID: accountID, mailbox: mailbox, done: done, total: total)
            await throttledRefresh()
        case .rulesRan(let accountID, let runs):
            // The lists were read again for the `mailChanged` before it.
            await rulesRan(runs, accountID: accountID, refreshes: false)
        case .pushConnecting, .pushDisconnected, .pushLoginFailed:
            return
        }
    }

    /// Continue a paused sync at once when the live connection came back.
    ///
    /// - Parameter reconnected: Whether the event just handled was a reconnect.
    private func resumePausedSync(ifReconnected reconnected: Bool) {
        if reconnected && sync.progress.hasPaused {
            Task { await self.syncNow() }
        }
    }

    /// Whether an event shows a dropped live connection working again.
    ///
    /// - Parameters:
    ///   - event: The event.
    ///   - states: The push states before recording it.
    /// - Returns: `true` for a new connection or mail news from an account that was disconnected.
    static func isReconnect(_ event: CoreEvent, states: [Int64: PushState]) -> Bool {
        switch event {
        case .mailChanged(let accountID, _), .pushConnected(let accountID):
            switch states[accountID] {
            case .disconnected, .connecting:
                return true
            case .live, .loginFailed, .none:
                return false
            }
        case .syncProgress, .pushConnecting, .pushDisconnected, .pushLoginFailed, .rulesRan:
            return false
        }
    }

    /// Refresh in place at most once per `progressRefreshInterval`: the first
    /// event refreshes at once, later ones within the interval schedule one
    /// trailing refresh. The sync's end always refreshes (`syncNow`).
    func throttledRefresh() async {
        let now: ContinuousClock.Instant = ContinuousClock.now
        if let last = lastProgressRefresh, now - last < progressRefreshInterval {
            guard pendingProgressRefresh == nil else {
                return
            }
            let wait: Duration = progressRefreshInterval - (now - last)
            pendingProgressRefresh = Task { @MainActor [weak self] in
                try? await Task.sleep(for: wait)
                guard let self else {
                    return
                }
                self.pendingProgressRefresh = nil
                self.lastProgressRefresh = ContinuousClock.now
                await self.refreshLive()
            }
            return
        }
        lastProgressRefresh = now
        await refreshLive()
    }

    /// After a first or large sync completes, move the account's notification
    /// mark to the latest stored message, so only mail stored later notifies
    /// (also for accounts that never had a mark).
    func settleNotificationMarks() async {
        for section in sidebar.sections {
            await settleNotificationMark(section.id)
        }
    }

    /// After an account's round: when it succeeded and was a first or large
    /// sync (or the account has no mark yet), move its notification mark to
    /// the latest stored message.
    ///
    /// - Parameter accountID: The account.
    func settleNotificationMark(_ accountID: Int64) async {
        guard sync.succeededAccounts.contains(accountID) else {
            return
        }
        if sync.completedLargeSyncs.contains(accountID) || notificationSettings.lastNotified(accountID) == nil {
            await notifier.markAllSeen(accountID: accountID)
        }
    }

    /// Turn an account's notifications on or off; turning them on for an
    /// account without a mark sets it to the latest stored message first.
    ///
    /// - Parameters:
    ///   - on: The wanted state.
    ///   - accountID: The account.
    public func setNotifications(_ on: Bool, for accountID: Int64) async {
        if on && notificationSettings.lastNotified(accountID) == nil {
            await notifier.markAllSeen(accountID: accountID)
        }
        notificationSettings.setNotifies(on, for: accountID)
    }

    /// Refresh everything visible without losing the selection: sidebar
    /// counts, the loaded list window (rows keep their ids, so the selection
    /// and scroll position stay), the open conversation and those of the mail tabs.
    /// The open conversation is read again also when the list has no row for it
    /// any more. A message that arrived expands, and so counts as read, only
    /// in the conversation on screen while the app is in front: the one new
    /// mail is not notified for (`notifyNewMail`).
    public func refreshLive() async {
        spotlight.schedule()
        await sidebar.load()
        await list.reload()
        await refreshOpenConversations()
        await refreshDrafts()
    }

    /// Read the conversations open in the mailbox tab and in the mail tabs
    /// and windows again, after a change of the store.
    func refreshOpenConversations() async {
        for shown in [reader] + conversationTabs.map(\.reader) {
            await refreshConversation(in: shown)
        }
    }

    /// Read an open conversation again and mark what arrived and expanded
    /// read. When it became part of another one, that is read. When another
    /// row is opened in the reader before its row was looked up, also one of
    /// the same conversation, the row opened now is looked up instead.
    ///
    /// - Parameter shown: The reader that shows it.
    func refreshConversation(in shown: ReaderModel) async {
        let service: MailService = self.service
        var opening: Int
        var known: MessageRow
        var stored: MessageRow?
        repeat {
            guard let row = shown.knownRow else {
                return
            }
            opening = shown.loads
            known = row
            stored = await Background.value { try? service.messageRow(messageId: row.id) }
        } while opening != shown.loads
        guard let thread = shown.state.row?.threadId else {
            return
        }
        let row: MessageRow = currentRow(of: known, in: shown, stored: stored)
        let arrived: [MessageRow] = await shown.reloadThread(
            row: row, movedFrom: thread,
            isSeen: { [weak self, weak shown] in
                guard let self, let shown else {
                    return false
                }
                return self.isLookedAt(shown)
            })
        await markExpandedRead(arrived, in: shown)
    }

    /// Whether a reader is on screen in the app in front.
    ///
    /// - Parameter shown: The reader.
    /// - Returns: `false` for one behind another tab, or while another app is in front.
    private func isLookedAt(_ shown: ReaderModel) -> Bool {
        shown === activeReader && environment.isAppActive()
    }

    /// The row of an open conversation, as the list has it now for the
    /// mailbox tab's reader (it may stand for another message than when the
    /// conversation was opened), else as the reader has it. A row whose
    /// mailbox was not known takes the one the core knows by now for the
    /// same message; the list can have been read before that was known.
    ///
    /// - Parameters:
    ///   - known: The row the reader knows it by.
    ///   - shown: The reader.
    ///   - stored: That row's message as the core has it now; `nil` when it has not.
    /// - Returns: The row, of the conversation that message belongs to now.
    private func currentRow(of known: MessageRow, in shown: ReaderModel, stored: MessageRow?) -> MessageRow {
        let threadID: Int64 = stored?.threadId ?? known.threadId
        var row: MessageRow = known
        row.threadId = threadID
        if shown === reader {
            row = listedRow(ofThread: threadID) ?? row
        }
        if let stored, stored.id == row.id {
            row.mailboxId = row.mailboxId ?? stored.mailboxId
        }
        return row
    }

    /// The row the mailbox tab's list has for a conversation.
    ///
    /// - Parameter threadID: The conversation.
    /// - Returns: The selected row, else a conversation row; `nil` when
    ///   neither is of that conversation.
    private func listedRow(ofThread threadID: Int64) -> MessageRow? {
        if let selected = list.selectedRow, selected.threadId == threadID {
            return selected
        }
        return list.showsConversations ? list.rows.first { $0.threadId == threadID } : nil
    }

    // MARK: Onboarding

    /// Open onboarding to add an account (or bring it forward if open).
    public func beginOnboarding() {
        if onboarding == nil {
            let model: OnboardingModel = OnboardingModel(
                service: service, secrets: secrets, opener: environment.urlOpener,
                suggestedName: SuggestedName.forNewAccount(accounts: sidebar.accounts, userFullName: environment.userFullName()),
                looksUp: environment.startsServices)
            model.willStoreSecret = { [leftSecrets] in await leftSecrets.keep($0) }
            model.onSecretSettled = { [leftSecrets] in leftSecrets.settled($0) }
            model.onSecretsLeft = { [leftSecrets, service] in await leftSecrets.giveBack($0, service: service) }
            model.onAdded = { [weak self] id in await self?.accountAdded(id, fixed: false) }
            model.offersSearchByMeaning = { [weak self] in await self?.shouldOfferSearchByMeaning() ?? false }
            model.onSearchByMeaningChoice = { [weak self] enabled in self?.setSearchByMeaning(enabled) }
            onboarding = model
        }
        wantsOnboardingWindow = true
    }

    /// Open onboarding to sign an account in again after its sign-in failed:
    /// the Google step for a Google account, the password form otherwise.
    ///
    /// - Parameter accountID: The account.
    public func beginSignInFix(for accountID: Int64) {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return
        }
        beginSignInFix(account: account)
    }

    /// Open the account form on an account's servers ("Edit servers…").
    ///
    /// - Parameter accountID: The account; nothing opens for one that signs
    ///   in on a web page or whose servers are Gmail's.
    public func beginEditingServers(of accountID: Int64) {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }), OnboardingModel.canEditServers(of: account) else {
            return
        }
        beginSignInFix(account: account, editsServers: true)
    }

    /// Open onboarding to sign a given account in again (development
    /// snapshots pass a sample account that is not in the sidebar).
    ///
    /// - Parameters:
    ///   - account: The account.
    ///   - editsServers: Whether its servers are to be edited rather than its sign-in fixed.
    func beginSignInFix(account: AccountInfo, editsServers: Bool = false) {
        let model: OnboardingModel = OnboardingModel(
            fixing: account, editsServers: editsServers, proposed: account.canSync ? nil : backup.proposedServers[account.id],
            service: service, secrets: secrets, opener: environment.urlOpener, looksUp: environment.startsServices)
        // One an import added was never signed in to here: it starts like a new one.
        let isKnown: Bool = account.canSync
        model.willStoreSecret = { [leftSecrets] in await leftSecrets.keep($0) }
        model.onSecretSettled = { [leftSecrets] in leftSecrets.settled($0) }
        model.onSecretsLeft = { [leftSecrets, service] in await leftSecrets.giveBack($0, service: service) }
        model.onAdded = { [weak self] id in
            self?.backup.proposedServers[id] = nil
            await self?.accountAdded(id, fixed: isKnown)
        }
        onboarding = model
        wantsOnboardingWindow = true
    }

    /// The view opened the onboarding window.
    public func onboardingWindowOpened() {
        wantsOnboardingWindow = false
    }

    /// The onboarding window closed; forget its model (and any password in
    /// it), abandoning a Google sign-in still waiting for the browser.
    public func onboardingClosed() {
        onboarding?.cancelBrowserSignIn()
        onboarding?.password = ""
        let closed: OnboardingModel? = onboarding
        onboarding = nil
        continueImportedSignIns(after: closed)
    }

    /// After an account was added or its password fixed: load it, sync it
    /// (the first-sync banner shows meanwhile; search works throughout), then
    /// start (or restart) its live updates.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - fixed: Whether this fixed a password (live updates restart) rather than adding.
    func accountAdded(_ accountID: Int64, fixed: Bool) async {
        if !fixed {
            // A new account may get the id of one removed earlier in this run.
            sync.endRemoval(accountID)
            delivery.endRemoval(accountID)
            push.endRemoval(accountID)
        }
        await sidebar.load()
        if !fixed {
            // Its key store has not been read: a key kept there signs from
            // the first message, and the core waits for this read before
            // it takes the account to have none.
            await rereadCredentials()
        }
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return
        }
        // A fixed account may have new servers: look them up again when needed.
        activityServerCache[accountID] = nil
        if let duration = onboarding?.checkDuration {
            logSignedIn(accountID, duration: duration)
        }
        // A link that launched the app before it had an account can be written now.
        openPendingMailtoLinks()
        if notificationSettings.notifies(accountID) {
            // The first account added: ask now (later ones find the answer remembered).
            await notifier.requestAuthorizationIfNeeded()
        }
        // Live updates start before the (possibly long) first sync.
        if fixed {
            await push.start(account)
        } else {
            await push.startIfNeeded(account)
        }
        if !fixed {
            let name: String = AccountText.name(of: account)
            firstSync = FirstSyncState(accountID: accountID, accountName: name, isDone: false)
            if list.source == .none || sidebar.selection == nil, let selection = sidebar.defaultSelection {
                await select(selection)
            }
        }
        // Starts even while other accounts sync; its completion work runs in `accountSynced`.
        _ = await sync.syncAll(accounts: [account], firstSync: fixed ? [] : [accountID])
        if !fixed {
            firstSync?.isDone = true
        }
    }

    /// Hide the first-sync banner and "ready" state.
    public func dismissFirstSync() {
        firstSync = nil
    }
}
