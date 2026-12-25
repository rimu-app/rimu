import Foundation
import RimuCore

/// Blocked senders: "Block Sender" / "Unblock Sender" in a conversation's
/// menu, and the list in Settings › Rules. New mail from a blocked address
/// goes to Spam when Rimu receives it; mail already here stays.
extension AppModel {
    /// The address "Block Sender" would act on for a row: the sender of the
    /// message the row shows, lower-cased. None when that sender is unknown
    /// or is one of the user's own addresses, which are never offered.
    ///
    /// - Parameter row: The row.
    /// - Returns: The address, or `nil` when the menu has no sender line.
    func blockableSender(of row: MessageRow) -> String? {
        guard let email = row.fromEmail?.trimmingCharacters(in: .whitespaces).lowercased(), !email.isEmpty,
            !SenderAddresses.own(sidebar.accounts).contains(email)
        else {
            return nil
        }
        return email
    }

    /// The menu's sender line for a row.
    ///
    /// - Parameter row: The row.
    /// - Returns: "Unblock Sender" for a blocked sender, "Block Sender" for
    ///   another, `nil` when the row has no blockable sender.
    func senderBlockItem(for row: MessageRow) -> SenderBlockItem? {
        blockableSender(of: row).map { blockedSenders.isBlocked($0) ? .unblock : .block }
    }

    /// Block or unblock a sender: applies at once and offers undo with
    /// "Blocked <address>" or "Unblocked <address>". A failure changes
    /// nothing and shows "Block Sender failed: …" (or "Unblock Sender …").
    ///
    /// - Parameters:
    ///   - address: The sender's address.
    ///   - blocked: Whether its new mail goes to Spam from now on.
    public func setSenderBlocked(_ address: String, blocked: Bool) async {
        do {
            try await storeSenderBlocked(address, blocked: blocked)
        } catch {
            let command: String = (blocked ? RowMenuItem.blockSender : RowMenuItem.unblockSender).title
            notice = "\(command) failed: \(ErrorText.describe(error))"
            return
        }
        undo.present(
            UndoOffer(
                kind: .senderBlock(address: address, wasBlocked: !blocked, inSettings: false),
                label: blocked ? BlockedSenderText.blocked(address) : BlockedSenderText.unblocked(address)))
        runningTurn?.arrive()
    }

    /// Remove a sender from the blocked list (Settings › Rules): applies at
    /// once and offers undo. A failure changes nothing and shows the Danger
    /// banner "Couldn't remove <address>" in the pane, whose Retry tries again.
    ///
    /// - Parameter address: The sender's address.
    public func removeBlockedSender(_ address: String) async {
        do {
            try await storeSenderBlocked(address, blocked: false)
        } catch {
            blockedSenders.removalFailure = address
            return
        }
        blockedSenders.removalFailure = nil
        undo.present(
            UndoOffer(
                kind: .senderBlock(address: address, wasBlocked: true, inSettings: true),
                label: BlockedSenderText.unblocked(address)))
    }

    /// Retry the failed removal (the banner's Retry).
    public func retryBlockedSenderRemoval() async {
        guard let address = blockedSenders.removalFailure else {
            return
        }
        await removeBlockedSender(address)
    }

    /// Undo a block or an unblock: put the sender back as it was. A failure shows as a notice.
    ///
    /// - Parameters:
    ///   - address: The sender's address.
    ///   - blocked: Whether it was blocked before.
    /// - Returns: Whether it was taken back; a notice says why not.
    func restoreSenderBlock(_ address: String, blocked: Bool) async -> Bool {
        do {
            if let error = try await storeSenderBlocked(address, blocked: blocked) {
                throw error
            }
            return true
        } catch {
            notice = "Could not change the blocked sender: \(ErrorText.describe(error))"
            return false
        }
    }

    /// Store a sender's blocked state in the core, then read the list again.
    ///
    /// - Parameters:
    ///   - address: The sender's address.
    ///   - blocked: Whether it is blocked.
    /// - Returns: Why the list could not be read again; `nil` when it was.
    /// - Throws: The core's error; nothing changed then.
    @discardableResult
    private func storeSenderBlocked(_ address: String, blocked: Bool) async throws -> Error? {
        let service: MailService = self.service
        try await Background.run { try service.setSenderBlocked(address: address, blocked: blocked) }
        return await blockedSenders.load()
    }
}

/// The undo bar's wording for blocked senders.
public enum BlockedSenderText {
    /// "Blocked <address>".
    ///
    /// - Parameter address: The sender's address.
    /// - Returns: The text.
    public static func blocked(_ address: String) -> String {
        "Blocked \(address)"
    }

    /// "Unblocked <address>".
    ///
    /// - Parameter address: The sender's address.
    /// - Returns: The text.
    public static func unblocked(_ address: String) -> String {
        "Unblocked \(address)"
    }
}
