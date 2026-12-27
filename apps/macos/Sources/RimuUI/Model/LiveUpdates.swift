import Foundation
import Observation
import RimuCore

/// Receives the core's background events and hands them to the main actor.
///
/// The core calls `onEvent` on its own thread; the handler runs on the main
/// actor, in order of arrival.
public final class CoreEventRelay: CoreObserver, @unchecked Sendable {
    /// Receives each event on the main actor.
    private let handler: @MainActor @Sendable (CoreEvent) -> Void

    /// Create a relay.
    ///
    /// - Parameter handler: Receives each event on the main actor.
    public init(handler: @escaping @MainActor @Sendable (CoreEvent) -> Void) {
        self.handler = handler
    }

    /// Called by the core on a background thread.
    ///
    /// - Parameter event: What changed.
    public func onEvent(event: CoreEvent) {
        let handler: @MainActor @Sendable (CoreEvent) -> Void = self.handler
        Task { @MainActor in
            handler(event)
        }
    }
}

extension CoreEvent {
    /// The account the event is about.
    public var accountID: Int64 {
        switch self {
        case .mailChanged(let accountId, _), .syncProgress(let accountId, _, _, _), .pushConnecting(let accountId),
            .pushConnected(let accountId), .pushDisconnected(let accountId, _, _), .pushLoginFailed(let accountId, _),
            .rulesRan(let accountId, _):
            return accountId
        }
    }
}

/// The live (IMAP IDLE) state of one account.
public enum PushState: Equatable, Sendable {
    /// Connected, or not reported otherwise.
    case live
    /// The connection dropped; retrying after the given seconds.
    case disconnected(retryIn: UInt64)
    /// The connection dropped and an attempt to reconnect is under way (the
    /// wait is over, or a check was asked for).
    case connecting
    /// The server refused the password; live updates stopped until it is fixed.
    case loginFailed
}

/// Starts and stops live inbox updates per account and keeps their state.
///
/// Push starts for an account after its first successful sync (password from
/// the SecretStore), once; it is restarted after a password fix and stopped
/// on quit. The five-minute full sync stays as the safety net. An account
/// being removed is not started, and its events are not recorded
/// (`beginRemoval`).
@MainActor
@Observable
public final class PushCoordinator {
    /// The state of each account that reported something.
    public private(set) var states: [Int64: PushState] = [:]
    /// Accounts with a running live connection.
    public private(set) var running: Set<Int64> = []
    /// Accounts being removed, or removed in this run.
    @ObservationIgnored private var removing: Set<Int64> = []

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Where secrets come from.
    @ObservationIgnored private let secrets: SecretStore
    /// Whether connections start at all (off in a snapshot run).
    @ObservationIgnored private let isOn: Bool

    /// Create a coordinator.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - secrets: Where secrets come from.
    ///   - isOn: Whether it runs at all; a snapshot run has it off.
    public init(service: MailService, secrets: SecretStore, isOn: Bool = true) {
        self.service = service
        self.secrets = secrets
        self.isOn = isOn
    }

    /// Start live updates for an account unless they already run (or it is
    /// being removed).
    ///
    /// - Parameter account: The account (its last sync succeeded).
    public func startIfNeeded(_ account: AccountInfo) async {
        guard account.canSync, !running.contains(account.id), !removing.contains(account.id) else {
            return
        }
        await start(account)
    }

    /// Start (or restart) live updates for an account, reading its password
    /// off the main thread; nothing for an account being removed (one whose
    /// removal begins meanwhile is stopped by the core's removal).
    ///
    /// - Parameter account: The account.
    public func start(_ account: AccountInfo) async {
        guard isOn, !removing.contains(account.id) else {
            return
        }
        let service: MailService = self.service
        let secrets: SecretStore = self.secrets
        let id: Int64 = account.id
        let email: String = account.email
        let started: Bool = (try? await Background.run { () throws -> Bool in
            guard let secret = secrets.secret(for: email) else {
                return false
            }
            try service.startPush(accountId: id, secret: secret)
            return true
        }) ?? false
        if started && !removing.contains(id) {
            running.insert(id)
            states[id] = .live
        }
    }

    /// Mark an account as being removed: forget its connection and state,
    /// start nothing for it and ignore its events from now on. The core's
    /// removal stops the connection itself and waits for it. The mark stays
    /// after the removal, so a late event is ignored too, until `endRemoval`.
    ///
    /// - Parameter accountID: The account.
    public func beginRemoval(_ accountID: Int64) {
        removing.insert(accountID)
        running.remove(accountID)
        states[accountID] = nil
    }

    /// Let an account have live updates again: its removal failed, or a new
    /// account got the id of a removed one.
    ///
    /// - Parameter accountID: The account.
    public func endRemoval(_ accountID: Int64) {
        removing.remove(accountID)
    }

    /// Stop one account's live connection and forget its state (a removed account).
    ///
    /// - Parameter accountID: The account.
    public func stop(_ accountID: Int64) async {
        let service: MailService = self.service
        let wasRunning: Bool = running.remove(accountID) != nil
        states[accountID] = nil
        guard wasRunning else {
            return
        }
        _ = try? await Background.run { service.stopPush(accountId: accountID) }
    }

    /// Stop every live connection (on quit), off the main thread.
    public func stopAll() async {
        let service: MailService = self.service
        let ids: [Int64] = Array(running)
        running.removeAll()
        _ = try? await Background.run {
            for id in ids {
                service.stopPush(accountId: id)
            }
        }
    }

    /// Make every running live connection check for mail now ("Receive
    /// Mail"), off the main thread: one waiting to reconnect tries at once,
    /// a live one syncs its inbox again. The states follow from the events.
    ///
    /// - Parameter accounts: The accounts to check; all of them by default.
    public func checkNow(_ accounts: Set<Int64>? = nil) async {
        let service: MailService = self.service
        let ids: [Int64] = (accounts.map(running.intersection) ?? running).sorted()
        guard !ids.isEmpty else {
            return
        }
        _ = try? await Background.run {
            for id in ids {
                _ = service.refreshPush(accountId: id)
            }
        }
    }

    /// Record an event from the core; one of an account being removed is ignored.
    ///
    /// - Parameter event: The event.
    public func record(_ event: CoreEvent) {
        guard !removing.contains(event.accountID) else {
            return
        }
        switch event {
        case .mailChanged(let accountId, _):
            if states[accountId] != nil {
                states[accountId] = .live
            }
        case .pushConnecting(let accountId):
            // Only a dropped connection shows its attempts: the first attempt
            // of a healthy one is the normal start.
            if case .disconnected = states[accountId] {
                states[accountId] = .connecting
            }
        case .pushConnected(let accountId):
            // Only an account that reported trouble has a state to clear; a
            // refused sign-in stays until the password is fixed.
            switch states[accountId] {
            case .disconnected, .connecting:
                states[accountId] = .live
            case .live, .loginFailed, .none:
                break
            }
        case .pushDisconnected(let accountId, _, let retryIn):
            states[accountId] = .disconnected(retryIn: retryIn)
        case .pushLoginFailed(let accountId, _):
            states[accountId] = .loginFailed
            running.remove(accountId)
        case .syncProgress, .rulesRan:
            return
        }
    }

    /// The live-update text for a refused sign-in.
    static let signInFailedText: String = "Sign-in failed"
    /// The live-update text while a dropped connection reconnects (Figma
    /// "Receive mail · entry points", "Reconnecting").
    static let connectingText: String = "Connecting…"

    /// The account whose sign-in failed, if any (the status line offers a fix).
    public var loginFailedAccount: Int64? {
        states.filter { $0.value == .loginFailed }.keys.min()
    }

    /// The quiet status text for live updates, if something is wrong:
    /// "Sign-in failed" first, then "Connecting…" while any dropped
    /// connection is reconnecting, then "Offline, retrying in N s".
    public var statusText: String? {
        if loginFailedAccount != nil {
            return Self.signInFailedText
        }
        if states.values.contains(.connecting) {
            return Self.connectingText
        }
        let retries: [UInt64] = states.values.compactMap { state in
            switch state {
            case .disconnected(let retryIn):
                return retryIn
            case .live, .connecting, .loginFailed:
                return nil
            }
        }
        guard let soonest = retries.min() else {
            return nil
        }
        return "Offline, retrying in \(soonest) s"
    }
}
