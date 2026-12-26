import Foundation
import RimuCore

/// Delivering queued mail and actions between sync rounds: the main
/// window model's side of `DeliveryCoordinator`.
extension AppModel {
    /// Offer undo for a queued archive / trash / flag / read action, and
    /// deliver that account's actions once the undo window has passed
    /// (debounced: quick actions make one pass after the last).
    ///
    /// - Parameter offer: The offer (it names the account).
    func offerUndo(_ offer: UndoOffer) {
        undo.present(offer)
        if let accountID = offer.accountID {
            delivery.schedule(.actions(accountID: accountID), after: DeliveryCoordinator.actionDelay)
        }
    }

    /// One delivery pass per account that can sync (at launch).
    func deliverAll() {
        for account in sidebar.accounts where account.canSync {
            delivery.deliver(account.id)
        }
    }

    /// On the sync tick: deliver for the accounts mid-round (idle accounts
    /// start a round, which delivers by itself).
    func deliverForSyncingAccounts() {
        for accountID in sync.syncingAccounts.sorted() {
            delivery.deliver(accountID)
        }
    }

    /// After a pass: read the outbox again (the status line's "1 sending"
    /// and "1 failed"), and when mail went out or failed, the list and the
    /// open conversations too (a delivered message replaces its outgoing
    /// row; a failed one reads "Not sent"); then log what happened in Activity
    /// and tell which Undos had to be given up.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - outcome: How the pass ended.
    ///   - duration: How long it took.
    func delivered(_ accountID: Int64, outcome: DeliveryOutcome, duration: Duration) async {
        await outbox.refresh()
        if case .delivered(let summary) = outcome, summary.sent > 0 || summary.sendFailures > 0 {
            await refreshLive()
        }
        var sendErrors: [String] = []
        if case .delivered(let summary) = outcome, summary.sendFailures > 0 {
            sendErrors = outbox.failedEntries.compactMap(\.error)
        }
        let servers: ServerInfo? = await activityServers(for: accountID)
        for entry in ActivityEvents.delivery(
            accountID: accountID, accountName: accountName(accountID) ?? "", outcome: outcome, duration: duration,
            servers: servers, sendErrors: sendErrors, now: Date())
        {
            activity.record(entry)
        }
        if case .delivered(let summary) = outcome {
            await tellLostUndos(summary.lostUndos, accountID: accountID, accountName: accountName(accountID) ?? "")
        }
    }
}
