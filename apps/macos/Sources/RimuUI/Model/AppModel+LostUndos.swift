import Foundation
import RimuCore

/// Telling that an accepted Undo had to be given up: a row in the Activity
/// log and the error toast, whose "Details" opens that row.
extension AppModel {
    /// Log the Undos a sync round or a delivery reported as given up, one row
    /// for the messages of each that share source and target, and show the
    /// toast about the latest row. The subjects are read again just before, as
    /// the search of encrypted mail may have been turned off meanwhile.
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
        var mailboxes: [MailboxInfo] = []
        var current: [LostUndoInfo] = []
        var revision: Int
        // Read again when the choice about the search changed meanwhile: the log has forgotten what it had by then.
        repeat {
            revision = encryption.searchChoiceRevision
            let wasTurnedOff: Bool = encryption.wasSearchTurnedOff
            (mailboxes, current) = await Background.value {
                let mailboxes: [MailboxInfo] = (try? service.mailboxes(accountId: accountID)) ?? []
                return (mailboxes, lost.map { Self.withCurrentSubject($0, from: service, wasSearchTurnedOff: wasTurnedOff) })
            }
        } while revision != encryption.searchChoiceRevision
        for group in ActivityEvents.lostUndoGroups(current, mailboxes: mailboxes) {
            let entry: ActivityEntry = ActivityEvents.lostUndo(
                accountID: accountID, accountName: accountName, group: group, now: Date())
            activity.record(entry, isNew: true)
            showLostUndo(entry)
        }
    }

    /// A lost Undo with the subject the lists show of its message now.
    ///
    /// - Parameters:
    ///   - undo: The lost Undo as the core told it.
    ///   - service: The mail core. Blocks; call off the main thread.
    ///   - wasSearchTurnedOff: Whether the search of encrypted mail was
    ///     turned off since the app started: the subject may be from before that.
    /// - Returns: The lost Undo; as it was when the message is gone, but
    ///   without a subject when that may be from inside an encrypted message
    ///   the search was turned off for, or when the message cannot be read.
    nonisolated private static func withCurrentSubject(
        _ undo: LostUndoInfo, from service: MailService, wasSearchTurnedOff: Bool
    ) -> LostUndoInfo {
        var current: LostUndoInfo = undo
        do {
            if let row = try service.messageRow(messageId: undo.messageId) {
                current.subject = row.subject
            } else if wasSearchTurnedOff {
                current.subject = ""
            }
        } catch {
            current.subject = ""
        }
        return current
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
