import Foundation
import RimuCore

/// "Unsubscribe" in a message's sender row: nothing is sent before the
/// popover's button is pressed. The core decides what a message offers and
/// carries the request out from the stored message; the app never hands it
/// an address of its own.
extension AppModel {
    /// The popover's button: leave the list the way the message offers.
    ///
    /// - One-click: the core asks the list's server; then the link reads
    ///   "Unsubscribe requested" and the bar says "Unsubscribe request sent".
    /// - Email: the core queues the email like any message; the bar says
    ///   "Unsubscribe email sent" with Undo while the undo-send delay runs.
    /// - Web page: the page opens in the browser; nothing is marked.
    ///
    /// A request that fails marks nothing and shows "Unsubscribe failed: …".
    ///
    /// - Parameters:
    ///   - row: The message.
    ///   - reader: The reader showing it, whose popover closes.
    public func unsubscribe(from row: MessageRow, in reader: ReaderModel) async {
        reader.closeUnsubscribe()
        guard case .link(let offer)? = unsubscribe.state(for: row.id), !unsubscribe.sending.contains(row.id) else {
            return
        }
        switch offer.method {
        case .oneClick:
            await requestOneClick(row.id, sender: offer.sender)
        case .email:
            await sendUnsubscribeEmail(row, sender: offer.sender)
        case .webPage(let url, _):
            if let page = URL(string: url), page.scheme?.lowercased() == "https" {
                openURL(page)
            }
        }
    }

    /// Send the one-click request and report it.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - sender: Its sender's address.
    private func requestOneClick(_ messageID: UInt64, sender: String) async {
        let service: MailService = self.service
        unsubscribe.sending.insert(messageID)
        defer { unsubscribe.sending.remove(messageID) }
        do {
            try await Background.run { try service.unsubscribeOneClick(messageId: messageID) }
        } catch {
            notice = "\(UnsubscribeText.link) failed: \(ErrorText.describe(error))"
            return
        }
        unsubscribe.mark(sender, requested: true)
        undo.announce(UndoOffer(kind: .done, label: UnsubscribeText.requestSent))
    }

    /// Queue the unsubscribe email, schedule its delivery and offer undo
    /// while the undo-send delay runs (no Undo when the delay is 0).
    ///
    /// - Parameters:
    ///   - row: The message.
    ///   - sender: Its sender's address.
    private func sendUnsubscribeEmail(_ row: MessageRow, sender: String) async {
        let service: MailService = self.service
        let undoSeconds: Int = general.undoSendSeconds
        let messageID: UInt64 = row.id
        unsubscribe.sending.insert(messageID)
        defer { unsubscribe.sending.remove(messageID) }
        let outboxID: Int64
        do {
            outboxID = try await Background.run {
                try service.unsubscribeEmail(messageId: messageID, undoSeconds: UInt32(max(0, undoSeconds)))
            }
        } catch {
            notice = "\(UnsubscribeText.link) failed: \(ErrorText.describe(error))"
            return
        }
        unsubscribe.mark(sender, requested: true)
        let accountID: Int64? = row.mailboxId.flatMap { sidebar.account(owning: $0)?.id }
        if undoSeconds > 0 {
            undo.present(
                UndoOffer(
                    kind: .unsubscribeEmail(outboxID: outboxID, sender: sender), label: UnsubscribeText.emailSent,
                    accountID: accountID),
                lifetime: .seconds(undoSeconds))
        } else {
            undo.announce(UndoOffer(kind: .done, label: UnsubscribeText.emailSent))
        }
        if let accountID {
            delivery.schedule(
                .send(outboxID: outboxID, accountID: accountID),
                after: DeliveryCoordinator.sendDelay(undoSeconds: undoSeconds))
        } else {
            deliverAll()
        }
        await outbox.refresh()
    }

    /// Undo the unsubscribe email: take it out of the outbox and show the
    /// link again. Too late, and the notice says so and the mark stays.
    ///
    /// - Parameters:
    ///   - outboxID: The queued email.
    ///   - sender: The list's sender address.
    func undoUnsubscribeEmail(outboxID: Int64, sender: String) async {
        delivery.cancelSend(outboxID: outboxID)
        let service: MailService = self.service
        do {
            let cancelled: Bool = try await Background.run { try service.cancelSend(outboxId: outboxID) }
            await outbox.refresh()
            guard cancelled else {
                notice = "Too late to undo: the message is already on its way."
                return
            }
            try await Background.run { try service.setUnsubscribeRequested(address: sender, requested: false) }
            unsubscribe.mark(sender, requested: false)
        } catch {
            notice = "Undo failed: \(ErrorText.describe(error))"
        }
    }
}
