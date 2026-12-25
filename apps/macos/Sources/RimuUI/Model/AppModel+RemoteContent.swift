import Foundation

/// The remote content note's links, for the mailbox tab's reader and mail tabs alike.
extension AppModel {
    /// Carry out a link of a message's remote content note in the reader
    /// showing it. When a sender rule cannot be stored (Always for this
    /// sender, Stop) the note keeps its state and the error toast "Couldn't
    /// save the rule" offers Retry, which repeats the same link.
    ///
    /// - Parameters:
    ///   - action: The link.
    ///   - messageID: The message.
    ///   - reader: The reader showing it (the mailbox tab's or a mail tab's).
    public func remoteContent(_ action: RemoteContentAction, messageID: UInt64, in reader: ReaderModel) async {
        do {
            try await reader.perform(action, on: messageID)
        } catch {
            showErrorToast(.ruleNotSaved) { [weak self, weak reader] in
                guard let reader else {
                    return
                }
                await self?.remoteContent(action, messageID: messageID, in: reader)
            }
        }
    }

    /// Remove a sender's always-load rule (Settings › Remote content):
    /// applies at once, renders that sender's open messages again, and offers
    /// undo. A failure changes nothing and shows the Danger banner
    /// "Couldn't remove <address>" in the pane, whose Retry tries again.
    ///
    /// - Parameter address: The sender's lower-cased address.
    public func removeRemoteSender(_ address: String) async {
        do {
            try await setRemoteSenderRule(address, always: false)
        } catch {
            remoteSenders.removalFailure = address
            return
        }
        remoteSenders.removalFailure = nil
        undo.present(UndoOffer(kind: .remoteSender(address: address), label: RemoteSenderText.removed(address)))
    }

    /// Retry the failed removal (the banner's Retry).
    public func retryRemoteSenderRemoval() async {
        guard let address = remoteSenders.removalFailure else {
            return
        }
        await removeRemoteSender(address)
    }

    /// Undo a removal: set the sender's rule again. A failure shows as a notice.
    ///
    /// - Parameter address: The sender's lower-cased address.
    /// - Returns: Whether it was taken back; a notice says why not.
    func restoreRemoteSender(_ address: String) async -> Bool {
        do {
            if let error = try await setRemoteSenderRule(address, always: true) {
                throw error
            }
            return true
        } catch {
            notice = "Could not change the rule: \(ErrorText.describe(error))"
            return false
        }
    }

    /// Set or clear a sender's rule in the core, then reload the list and
    /// render that sender's messages again in every open reader.
    ///
    /// - Parameters:
    ///   - address: The sender's lower-cased address.
    ///   - always: Whether its remote content always loads.
    /// - Returns: Why the list could not be read again; `nil` when it was.
    /// - Throws: The core's error; nothing changed then.
    @discardableResult
    private func setRemoteSenderRule(_ address: String, always: Bool) async throws -> Error? {
        let service: MailService = self.service
        try await Background.run { try service.setRemoteSender(address: address, always: always) }
        let unread: Error? = await remoteSenders.load()
        await reader.senderRuleChanged(address, always: always)
        for tab in conversationTabs {
            await tab.reader.senderRuleChanged(address, always: always)
        }
        return unread
    }
}
