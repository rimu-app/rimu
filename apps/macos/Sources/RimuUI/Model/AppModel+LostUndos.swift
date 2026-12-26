import Foundation
import RimuCore

/// Telling that an accepted Undo had to be given up: a row in the Activity
/// log and the error toast, whose "Details" opens that row.
extension AppModel {
    /// Log the Undos a sync round or a delivery reported as given up, one row
    /// for the messages of each that share source and target, and show the
    /// toast about the latest row.
    ///
    /// - Parameters:
    ///   - lost: The lost Undos, one for each message; the core names each once.
    ///   - accountID: The account.
    ///   - accountName: Its name.
    func tellLostUndos(_ lost: [LostUndoInfo], accountID: Int64, accountName: String) async {
        guard !lost.isEmpty else {
            return
        }
        let service: MailService = self.service
        let mailboxes: [MailboxInfo] =
            (try? await Background.run { try service.mailboxes(accountId: accountID) }) ?? []
        for group in ActivityEvents.lostUndoGroups(lost, mailboxes: mailboxes) {
            let entry: ActivityEntry = ActivityEvents.lostUndo(
                accountID: accountID, accountName: accountName, group: group, now: Date())
            activity.record(entry, isNew: true)
            showLostUndo(entry)
        }
    }

    /// Show the error toast about a lost Undo. It comes by itself, not after
    /// something the user did, so it waits until an undo bar on screen is gone.
    ///
    /// - Parameter entry: The row of the Activity log that "Details" opens.
    private func showLostUndo(_ entry: ActivityEntry) {
        lostUndoToast?.cancel()
        lostUndoToast = Task { [weak self] in
            var waitedFor: UUID?
            while let undo = self?.undo, let offer = undo.offer, offer.id != waitedFor, let expiry = undo.expiryTask {
                waitedFor = offer.id
                await expiry.value
            }
            guard let self, !Task.isCancelled else {
                return
            }
            self.showErrorToast(.undoLost(entry.text)) { [weak self] in
                self?.activity.showError(entry)
                self?.activityWindowRequest += 1
            }
        }
    }
}
