import Foundation
import RimuCore

/// Replies and forwards shown in their conversation while they wait to go
/// out (the "Outgoing message" rows): their status, their links and keeping
/// the open conversations current as they are sent, undone or retried.
extension AppModel {
    /// The status of an outgoing row at a moment: the Outbox's phase for the
    /// entry (so both agree) and the undo window (`OutgoingRowStatus.of`).
    ///
    /// - Parameters:
    ///   - entry: The waiting message.
    ///   - date: The moment.
    /// - Returns: The status.
    func outgoingStatus(_ entry: OutboxEntry, at date: Date) -> OutgoingRowStatus {
        OutgoingRowStatus.of(entry, phase: outboxPhase(entry), now: date.timeIntervalSince1970)
    }

    /// Who an outgoing row's avatar stands for: the sending address with its
    /// display name (the account's name when that address has none).
    ///
    /// - Parameter entry: The waiting message.
    /// - Returns: The avatar's sender, one of the user's own.
    func outgoingSender(_ entry: OutboxEntry) -> AvatarSender {
        guard let account = sidebar.accounts.first(where: { $0.id == entry.accountId }) else {
            return AvatarSender(name: nil, email: entry.fromAddress.isEmpty ? nil : entry.fromAddress, isOwn: true)
        }
        let address: SenderAddressInfo = SenderAddresses.address(entry.fromAddress.isEmpty ? nil : entry.fromAddress, of: account)
        let name: String = address.displayName.isEmpty ? account.displayName : address.displayName
        return AvatarSender(name: name.isEmpty ? nil : name, email: address.email, isOwn: true)
    }

    /// Carry out a link of an outgoing row from a click: "Undo" is asked of the core with it.
    ///
    /// - Parameters:
    ///   - link: The link.
    ///   - id: The outbox id.
    /// - Returns: The task.
    @discardableResult
    func startOutgoingLink(_ link: OutgoingRowLink, for id: Int64) -> Task<Void, Never> {
        guard acceptsClickInFront() else {
            return Task {}
        }
        switch link {
        case .undo:
            return startUndoOutgoing(id)
        case .openInOutbox:
            noteChoice(.list)
            return startChanging(.list) { await self.openInOutbox(id) }
        case .retry:
            return Task { await retryOutgoingRow(id) }
        }
    }

    /// Carry out a link of an outgoing row.
    ///
    /// - Parameters:
    ///   - link: The link.
    ///   - id: The outbox id.
    public func outgoingLink(_ link: OutgoingRowLink, for id: Int64) async {
        await startOutgoingLink(link, for: id).value
    }

    /// "Undo" on a row in its undo window: exactly the undo bar's undo of
    /// that send (cancel it, save the draft again, reopen the editor it was
    /// sent from: compose window, Zen or the quick reply box), and its entry
    /// leaves the undo history and the bar. A send without an undo offer
    /// (sent again from the Outbox's "Moved to Drafts" undo) is taken out of
    /// the queue into compose, as the Outbox's Edit.
    ///
    /// - Parameter id: The outbox id.
    /// - Returns: The task.
    func startUndoOutgoing(_ id: Int64) -> Task<Void, Never> {
        guard let offer = undo.sendOffer(outboxID: id) else {
            return startOpeningEditor {
                Task {
                    await editOutgoing(id)
                    await refreshLive()
                }
            }
        }
        return startUndo(of: offer)
    }

    /// "Retry" on a failed row: the Outbox's Retry (due at once, its account
    /// delivered now), then the row shows the new state.
    ///
    /// - Parameter id: The outbox id.
    public func retryOutgoingRow(_ id: Int64) async {
        if !outbox.entries.contains(where: { $0.id == id }) {
            await outbox.refresh()
        }
        await retryOutgoing(id)
        await reloadOutgoingRows()
    }

    /// "Open in Outbox": show the Outbox in the mailbox tab with this message selected.
    ///
    /// - Parameter id: The outbox id.
    public func openInOutbox(_ id: Int64) async {
        if !outbox.entries.contains(where: { $0.id == id }) {
            await outbox.refresh()
        }
        // Before the Outbox shows: a command that waited for it begins then,
        // and a row clicked there from then on stays selected.
        outbox.select(id)
        await select(.outbox)
    }

    /// Read the outgoing rows of every open conversation again (the
    /// mailbox tab's and the mail tabs'), leaving their messages as they are.
    func reloadOutgoingRows() async {
        await reader.reloadOutgoing()
        for tab in conversationTabs {
            await tab.reader.reloadOutgoing()
        }
    }

    /// Right after the core queued a reply or forward: read the outbox and
    /// refresh the list and open conversations, so its row shows at once in
    /// its conversation and the list row moves to the top (all local reads,
    /// before any network work).
    func showQueuedMessage() async {
        await outbox.refresh()
        await refreshLive()
    }
}
