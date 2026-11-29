import Foundation

/// The remote content note's links, for the mailbox tab's reader and mail tabs alike.
extension AppModel {
    /// Carry out a link of a message's remote content note in the reader
    /// showing it; a failure shows as a notice.
    ///
    /// - Parameters:
    ///   - action: The link.
    ///   - messageID: The message.
    ///   - reader: The reader showing it (the mailbox tab's or a mail tab's).
    public func remoteContent(_ action: RemoteContentAction, messageID: UInt64, in reader: ReaderModel) async {
        do {
            try await reader.perform(action, on: messageID)
        } catch {
            notice = "\(action.title) failed: \(ErrorText.describe(error))"
        }
    }

    /// Remove a sender's always-load rule (Settings › Remote content):
    /// applies at once, renders that sender's open messages again, and offers
    /// undo. A failure shows as a notice.
    ///
    /// - Parameter address: The sender's lower-cased address.
    public func removeRemoteSender(_ address: String) async {
        guard await setRemoteSenderRule(address, always: false) else {
            return
        }
        undo.present(UndoOffer(kind: .remoteSender(address: address), label: RemoteSenderText.removed(address)))
    }

    /// Undo a removal: set the sender's rule again.
    ///
    /// - Parameter address: The sender's lower-cased address.
    func restoreRemoteSender(_ address: String) async {
        _ = await setRemoteSenderRule(address, always: true)
    }

    /// Set or clear a sender's rule in the core, then reload the list and
    /// render that sender's messages again in every open reader.
    ///
    /// - Parameters:
    ///   - address: The sender's lower-cased address.
    ///   - always: Whether its remote content always loads.
    /// - Returns: Whether the core stored the change.
    private func setRemoteSenderRule(_ address: String, always: Bool) async -> Bool {
        let service: MailService = self.service
        do {
            try await Background.run { try service.setRemoteSender(address: address, always: always) }
        } catch {
            notice = "Could not change the rule: \(ErrorText.describe(error))"
            return false
        }
        await remoteSenders.load()
        await reader.senderRuleChanged(address, always: always)
        for tab in tabs.tabs {
            await tab.reader.senderRuleChanged(address, always: always)
        }
        return true
    }
}
