import Foundation
import RimuCore

/// "Unsubscribe" in a message's sender row: nothing is sent before the
/// popover's button is pressed. The core decides what a message offers and
/// carries the request out from the stored message; the app never hands it
/// an address of its own.
extension AppModel {
    /// The popover's button: leave the list the way the message offers.
    ///
    /// - One-click: the popover stays open and its button reads
    ///   "Unsubscribing…" while the core asks the list's server. Then the
    ///   popover closes, the link reads "Unsubscribe requested" and the bar
    ///   says "Unsubscribe request sent"; or, when the request failed, the
    ///   popover says so and offers "Try Again", and nothing is marked.
    /// - Email: the popover closes and the core queues the email like any
    ///   message; the bar says "Unsubscribe email sent" with Undo while the
    ///   undo-send delay runs. A failure shows "Unsubscribe failed: …".
    /// - Web page: the popover closes and the page opens in the browser;
    ///   nothing is marked.
    ///
    /// - Parameters:
    ///   - row: The message.
    ///   - reader: The reader showing it, which holds the popover.
    public func unsubscribe(from row: MessageRow, in reader: ReaderModel) async {
        guard case .link(let offer)? = unsubscribe.state(for: row.id), !unsubscribe.sending.contains(row.id) else {
            if !unsubscribe.sending.contains(row.id) {
                reader.closeUnsubscribe()
            }
            return
        }
        switch offer.method {
        case .oneClick:
            await requestOneClick(row.id, sender: offer.sender, in: reader)
        case .email:
            reader.closeUnsubscribe()
            await sendUnsubscribeEmail(row, sender: offer.sender)
        case .webPage(let url, _):
            reader.closeUnsubscribe()
            if let page = URL(string: url), page.scheme?.lowercased() == "https" {
                openURL(page)
            }
        }
    }

    /// Send the one-click request and report it: in the popover while it
    /// is still open for the message, else (it was closed meanwhile) a
    /// failure goes to the notice bar.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - sender: Its sender's address.
    ///   - reader: The reader holding the popover.
    private func requestOneClick(_ messageID: UInt64, sender: String, in reader: ReaderModel) async {
        let service: MailService = self.service
        reader.unsubscribeFailed = false
        unsubscribe.sending.insert(messageID)
        defer { unsubscribe.sending.remove(messageID) }
        do {
            // A snapshot run shows the result without asking the sender's server.
            if environment.startsServices {
                try await Background.run { try service.unsubscribeOneClick(messageId: messageID) }
            }
        } catch {
            if reader.unsubscribePopover == messageID, case .oneClick(let host)? = unsubscribe.offers[messageID]?.method {
                reader.unsubscribeFailed = true
                Announcer.say(UnsubscribeText.failed(host: host))
            } else {
                notice = "\(UnsubscribeText.link) failed: \(ErrorText.describe(error))"
            }
            return
        }
        if reader.unsubscribePopover == messageID {
            reader.closeUnsubscribe()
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
        runningTurn?.arrive()
        await outbox.refresh()
    }

    /// Carry out `unsubscribe` from a click. Undo given from now on is about
    /// the email it sends; a web page or a request to the list's server
    /// holds nothing back.
    ///
    /// - Parameters:
    ///   - row: The message.
    ///   - reader: The reader that shows it.
    /// - Returns: The task.
    @discardableResult
    func startUnsubscribing(from row: MessageRow, in reader: ReaderModel) -> Task<Void, Never> {
        guard acceptsClick(in: reader) else {
            return Task {}
        }
        var change: TargetChange?
        if case .link(let offer)? = unsubscribe.state(for: row.id), case .email = offer.method {
            change = .flags
        }
        return startChanging(change) { await self.unsubscribe(from: row, in: reader) }
    }

    /// Show that an unsubscribe email was taken out of the outbox: its link
    /// is there again. Too late, and the notice says so and the mark stays.
    ///
    /// - Parameters:
    ///   - sender: The list's sender address.
    ///   - answer: What the core said (`askToTakeBack`).
    /// - Returns: Whether it was taken back; a notice says why not.
    func showUnsubscribeUndone(sender: String, answer: TimedUndoAnswer) async -> Bool {
        await outbox.refresh()
        guard tellWhetherCancelled(answer) else {
            return false
        }
        let service: MailService = self.service
        do {
            try await Background.run { try service.setUnsubscribeRequested(address: sender, requested: false) }
            unsubscribe.mark(sender, requested: false)
            return true
        } catch {
            notice = "Undo failed: \(ErrorText.describe(error))"
            return false
        }
    }
}
