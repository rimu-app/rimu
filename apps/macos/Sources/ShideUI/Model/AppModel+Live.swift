import Foundation
import ShideCore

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
    /// refresh the list, counts and open conversation in place.
    ///
    /// - Parameter event: The event.
    public func handle(_ event: CoreEvent) async {
        push.record(event)
        switch event {
        case .mailChanged(let accountID, let newMessages):
            await refreshLive()
            await notifyNewMail(accountID: accountID, newMessages: newMessages)
        case .pushDisconnected, .pushLoginFailed:
            return
        }
    }

    /// Refresh everything visible without losing the selection: sidebar
    /// counts, the loaded list window (rows keep their ids, so the selection
    /// and scroll position stay) and the open conversation.
    public func refreshLive() async {
        await sidebar.load()
        await list.reload()
        if let row = list.selectedRow {
            await reader.reloadThread(row: row)
        }
        await refreshDrafts()
    }

    /// Start live updates for every account whose last sync succeeded.
    func startPushForSyncedAccounts() async {
        for account in sidebar.accounts where sync.succeededAccounts.contains(account.id) {
            await push.startIfNeeded(account)
        }
    }

    // MARK: Onboarding

    /// Open onboarding to add an account (or bring it forward if open).
    public func beginOnboarding() {
        if onboarding == nil {
            let model: OnboardingModel = OnboardingModel(service: service, passwords: passwords)
            model.onAdded = { [weak self] id in await self?.accountAdded(id, fixed: false) }
            onboarding = model
        }
        wantsOnboardingWindow = true
    }

    /// Open onboarding at the password step for an account whose sign-in failed.
    ///
    /// - Parameter accountID: The account.
    public func beginPasswordFix(for accountID: Int64) {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return
        }
        let model: OnboardingModel = OnboardingModel(fixing: account, service: service, passwords: passwords)
        model.onAdded = { [weak self] id in await self?.accountAdded(id, fixed: true) }
        onboarding = model
        wantsOnboardingWindow = true
    }

    /// The view opened the onboarding window.
    public func onboardingWindowOpened() {
        wantsOnboardingWindow = false
    }

    /// The onboarding window closed; forget its model (and any password in it).
    public func onboardingClosed() {
        onboarding?.password = ""
        onboarding = nil
    }

    /// After an account was added or its password fixed: load it, sync it
    /// (the first-sync banner shows meanwhile; search works throughout), then
    /// start (or restart) its live updates.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - fixed: Whether this fixed a password (live updates restart) rather than adding.
    func accountAdded(_ accountID: Int64, fixed: Bool) async {
        await sidebar.load()
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return
        }
        if !fixed {
            let name: String = account.displayName.isEmpty ? account.email : account.displayName
            firstSync = FirstSyncState(accountID: accountID, accountName: name, isDone: false)
            if list.source == .none || sidebar.selection == nil, let selection = sidebar.defaultSelection {
                await select(selection)
            }
        }
        _ = await sync.syncAll(accounts: [account])
        await refreshAfterChange()
        if !fixed {
            firstSync?.isDone = true
        }
        if sync.succeededAccounts.contains(accountID) {
            if fixed {
                await push.start(account)
            } else {
                await push.startIfNeeded(account)
            }
        }
    }

    /// Hide the first-sync banner and "ready" state.
    public func dismissFirstSync() {
        firstSync = nil
    }

    // MARK: Quit

    /// Before quitting: save every open draft worth keeping, waiting at most
    /// `timeout`; then stop live updates and detach the observer.
    ///
    /// - Parameter timeout: The longest the quit may wait for saves.
    /// - Returns: `true` when every save finished in time.
    public func prepareForQuit(timeout: Duration) async -> Bool {
        let drafts: [ComposeModel] = compose.models.values.filter(\.shouldSave)
        let saving: Task<Void, Never> = Task { @MainActor in
            for draft in drafts {
                await draft.saveNow()
            }
        }
        let finished: Bool = await Deadline.wait(for: saving, timeout: timeout)
        await push.stopAll()
        let service: MailService = self.service
        _ = try? await Background.run { service.setObserver(observer: nil) }
        eventRelay = nil
        return finished
    }
}
