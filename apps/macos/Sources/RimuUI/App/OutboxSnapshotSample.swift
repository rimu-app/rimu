import Foundation
import RimuCore

/// Development snapshots only: the Figma "13 · Outbox" sample messages
/// (149:14967, offline 149:15400, empty 149:16071, a forward with an HTML
/// original 173:22655), shown in memory.
@MainActor
enum OutboxSnapshotSample {
    /// Show a state: "normal" (sending, failed, queued; the failed one
    /// selected), "offline" (two waiting; the first selected), "empty",
    /// "forward" (as "normal", the selected message being a forward whose
    /// HTML original is light-only: on the paper card in a dark appearance)
    /// or "unsigned" and "unencrypted" (as "normal", the failed message
    /// being one that could not be signed or encrypted).
    ///
    /// - Parameters:
    ///   - state: The state's name.
    ///   - model: The window model.
    static func show(_ state: String, in model: AppModel) async {
        let real: [Int64] = model.sidebar.accounts.map(\.id)
        let personal: Int64 = real.first ?? -1
        let work: Int64 = real.dropFirst().first ?? personal
        let today: Date = Calendar.current.startOfDay(for: Date())
        /// Unix seconds today at a time.
        func at(_ hour: Int, _ minute: Int) -> Int64 {
            Int64(today.timeIntervalSince1970) + Int64(hour * 3600 + minute * 60)
        }
        let anna: Person = Person(name: "Anna Petrova", email: "anna@example.com")
        let tomas: Person = Person(name: nil, email: "t.ruiz@old-domain.example")
        let mira: Person = Person(name: "Mira Chen", email: "mira@example.com")
        let pdf: AttachmentInfo = AttachmentInfo(filename: "invoice-2026-114.pdf", mime: "application/pdf", size: 188_416)
        /// An entry.
        func entry(_ id: Int64, _ account: Int64, _ subject: String, _ to: Person, _ queued: Int64, attempts: UInt32 = 0,
                   status: OutboxStatus = .queued, error: String? = nil, last: Int64? = nil) -> OutboxEntry {
            OutboxEntry(
                id: id, accountId: account, fromAddress: "", subject: subject, recipients: [to.email], status: status,
                error: error, attempts: attempts, queuedAt: queued, notBefore: queued, lastAttempt: last)
        }
        let refusal: String
        switch state {
        case "unsigned":
            // Figma 626:88311.
            refusal = "Could not sign: S/MIME certificate expired"
        case "unencrypted":
            // Figma 763:115379.
            refusal = "Could not encrypt: Tomás Ruiz’s key has expired"
        default:
            refusal = "Code: 550, Enhanced code: 5.1.1, Message: Mailbox unavailable"
        }
        let invoice: String = "Re: Invoice #2026-114 for November"
        let roadmap: String = "Re: Q1 roadmap draft"
        let hike: String = "Re: Saturday hike: two trail options"
        let bodies: [Int64: OutgoingMessage] = [
            -1: OutgoingMessage(
                document: "<p>Hi Anna,</p><p>Thanks, the invoice looks right. Two small things:</p><ul><li>Can you add the PO number?</li></ul><p>Gleb</p>",
                to: [anna], cc: [], bcc: [], attachments: [pdf]),
            -2: OutgoingMessage(
                document: "<p>Hi Tomás,</p><p>Keeping semantic search in v1 works for me. I'll update the roadmap tonight.</p><p>Gleb</p>",
                to: [tomas], cc: [], bcc: [], attachments: []),
            -3: OutgoingMessage(document: "<p>Either trail works for me.</p>", to: [mira], cc: [], bcc: [], attachments: []),
        ]
        let forwarded: OutgoingMessage = OutgoingMessage(
            document: "<p>Hi Mira,</p><p>Forwarding the winter roast offer.</p><p>Gleb</p>",
            to: [tomas], cc: [], bcc: [], attachments: [],
            quotedDocument: """
                <div style="font: 600 17px -apple-system; color: #15212C">The winter roast is here</div>
                <div style="font: 14px/22px -apple-system; color: #4D6071; margin-top: 10px">Dark chocolate, dried cherry and \
                a little smoke. We roast it for six weeks each winter, then it is gone until next year.</div>
                """,
            quotedNeedsLightPaper: true, quotedSender: ForwardSnapshotSample.sender,
            quotedDate: ForwardSnapshotSample.date)
        let summaries: [Int64: OutgoingSummary] = bodies.mapValues {
            OutgoingSummary(people: $0.to, bcc: $0.bcc, attachments: $0.attachments)
        }
        switch state {
        case "offline":
            model.outbox.snapshot = (
                phases: [-1: .waiting(attempts: 2), -3: .waiting(attempts: 0)], offline: true, messages: bodies)
            model.outbox.showForSnapshot(
                [entry(-1, work, invoice, anna, at(10, 4), attempts: 2, last: at(10, 4)), entry(-3, personal, hike, mira, at(9, 58))],
                summaries: summaries, selected: -1)
        case "empty":
            model.outbox.snapshot = (phases: [:], offline: false, messages: [:])
            model.outbox.showForSnapshot([], summaries: [:], selected: nil)
        case "forward":
            let failed: OutboxPhase = OutboxPresentation.phase(
                entry(-2, work, roadmap, tomas, at(10, 2), attempts: 3, status: .failed, error: refusal, last: at(10, 2)),
                now: at(10, 5), offline: false, passRunning: false, host: nil)
            model.outbox.snapshot = (
                phases: [-1: .sending, -2: failed, -3: .queued], offline: false,
                messages: bodies.merging([-2: forwarded]) { _, new in new })
            model.outbox.showForSnapshot(
                [
                    entry(-1, work, invoice, anna, at(10, 4)),
                    entry(-2, work, roadmap, tomas, at(10, 2), attempts: 3, status: .failed, error: refusal, last: at(10, 2)),
                    entry(-3, personal, hike, mira, at(9, 58)),
                ],
                summaries: summaries, selected: -2)
        default:
            let failed: OutboxPhase = OutboxPresentation.phase(
                entry(-2, work, roadmap, tomas, at(10, 2), attempts: 3, status: .failed, error: refusal, last: at(10, 2)),
                now: at(10, 5), offline: false, passRunning: false, host: nil)
            model.outbox.snapshot = (phases: [-1: .sending, -2: failed, -3: .queued], offline: false, messages: bodies)
            model.outbox.showForSnapshot(
                [
                    entry(-1, work, invoice, anna, at(10, 4)),
                    entry(-2, work, roadmap, tomas, at(10, 2), attempts: 3, status: .failed, error: refusal, last: at(10, 2)),
                    entry(-3, personal, hike, mira, at(9, 58)),
                ],
                summaries: summaries, selected: -2)
        }
        await model.select(.outbox)
    }
}
