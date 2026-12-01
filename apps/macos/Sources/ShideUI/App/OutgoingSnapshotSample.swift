import Foundation
import ShideCore

/// Development aid for `SHIDE_SNAPSHOT_OUTGOING=<state>`: after keys that
/// open a conversation (e.g. `j`), shows a reply to it as the Figma
/// "Outgoing message" row in that state (reading view frames 211:27699,
/// 211:28090, 211:28481, 211:28873; undo window 19:2054), in memory only,
/// without the network.
@MainActor
enum OutgoingSnapshotSample {
    /// The states that can be shown.
    enum State: String, CaseIterable {
        /// "Sending in 5 s" with Undo, and the undo bar.
        case undo
        /// "Sending…".
        case sending
        /// "Waiting for connection" (the app reads as offline).
        case waiting
        /// "Not sent" with Retry and Open in Outbox.
        case failed
        /// Delivered: a collapsed message from you in the row's place.
        case delivered

        /// The state for an environment value.
        ///
        /// - Parameter name: The value.
        init?(name: String) {
            self.init(rawValue: name)
        }
    }

    /// The Figma sample text of the reply.
    static let sampleText: String = "Thanks, the invoice looks right. Two small things…"
    /// The sample's outbox id (never a real one).
    static let sampleID: Int64 = -1

    /// Put the open conversation into a state.
    ///
    /// - Parameters:
    ///   - state: The state.
    ///   - model: The window model.
    ///   - settleSeconds: How long the run waits before the picture (the
    ///     undo countdown then reads "Sending in 5 s").
    static func show(_ state: State, in model: AppModel, settleSeconds: Double) {
        let reader: ReaderModel = model.activeReader
        guard let row = reader.state.row else {
            return
        }
        let account: AccountInfo? = row.mailboxId.flatMap { model.sidebar.account(owning: $0) } ?? model.sidebar.accounts.first
        let accountID: Int64 = account?.id ?? 0
        let email: String = account?.email ?? "me@example.com"
        let now: Int64 = Int64(Date().timeIntervalSince1970)
        /// The sample entry.
        func entry(status: OutboxStatus, notBefore: Int64, error: String? = nil, attempts: UInt32 = 0) -> OutboxEntry {
            OutboxEntry(
                id: sampleID, accountId: accountID, fromAddress: email, subject: "Re: \(row.subject)",
                recipients: [row.fromEmail ?? ""], status: status, error: error, attempts: attempts, queuedAt: now,
                notBefore: notBefore, lastAttempt: attempts > 0 ? now : nil, preview: sampleText)
        }
        switch state {
        case .undo:
            model.outbox.snapshot = (phases: [:], offline: false, messages: [:])
            let ends: Int64 = now + 5 + Int64(settleSeconds.rounded(.up))
            reader.showOutgoingForSnapshot([entry(status: .queued, notBefore: ends)])
            model.undo.present(
                UndoOffer(kind: .send(outboxID: sampleID, draftID: UUID()), label: "Sending…", accountID: accountID))
        case .sending:
            model.outbox.snapshot = (phases: [sampleID: .sending], offline: false, messages: [:])
            reader.showOutgoingForSnapshot([entry(status: .queued, notBefore: now - 1)])
        case .waiting:
            model.outbox.snapshot = (phases: [sampleID: .waiting(attempts: 0)], offline: true, messages: [:])
            reader.showOutgoingForSnapshot([entry(status: .queued, notBefore: now - 1)])
        case .failed:
            let refusal: String = "Code: 550, Enhanced code: 5.1.1, Message: Mailbox unavailable"
            model.outbox.snapshot = (
                phases: [sampleID: .failed(short: "550 mailbox unavailable", plain: "", attempts: 1)], offline: false,
                messages: [:])
            reader.showOutgoingForSnapshot([entry(status: .failed, notBefore: now - 1, error: refusal, attempts: 1)])
        case .delivered:
            model.outbox.snapshot = (phases: [:], offline: false, messages: [:])
            let name: String? = account.flatMap { $0.displayName.isEmpty ? nil : $0.displayName }
            let sent: MessageRow = MessageRow(
                id: UInt64.max - 1, threadId: row.threadId, date: now, subject: "Re: \(row.subject)", fromName: name,
                fromEmail: email, preview: sampleText, hasAttachments: false, isRead: true, isStarred: false, snippet: [],
                mailboxId: nil, threadCount: 1, meaningOnly: false)
            reader.showOutgoingForSnapshot([], delivered: [sent])
        }
    }
}
