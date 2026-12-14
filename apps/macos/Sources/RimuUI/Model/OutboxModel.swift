import Foundation
import Observation
import RimuCore

/// What the Outbox list knows about one message beyond its entry: the To
/// recipients with names and the attachment count (from `outgoingMessage`).
public struct OutgoingSummary: Equatable, Sendable {
    /// To and Cc recipients with names.
    public let people: [Person]
    /// Bcc addresses.
    public let bcc: [String]
    /// The attachments.
    public let attachments: [AttachmentInfo]
}

/// The Outbox: messages of all accounts waiting to be sent (queued, being
/// sent or failed), newest first, and the one selected in the Outbox list.
///
/// Names and attachments for the rows are read once per message, off the
/// main thread, and cached by outbox id; bodies are not kept. A refresh keeps
/// the selection while its message still waits; when it is gone (sent,
/// cancelled) the selection moves to the next row, or none.
@MainActor
@Observable
public final class OutboxModel {
    /// The waiting messages, newest first.
    public private(set) var entries: [OutboxEntry] = []
    /// Names and attachments per outbox id, once read.
    public private(set) var summaries: [Int64: OutgoingSummary] = [:]
    /// The message selected in the Outbox list.
    public private(set) var selectedID: Int64?

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Development snapshots only: the sample entries stay (refreshes do nothing).
    @ObservationIgnored private var pinned: Bool = false
    /// Development snapshots only: each sample's phase, whether the app reads as
    /// offline, and each sample's message as it will be sent.
    @ObservationIgnored var snapshot: (phases: [Int64: OutboxPhase], offline: Bool, messages: [Int64: OutgoingMessage])?

    /// Create a model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// How many messages wait (the sidebar count).
    public var waitingCount: Int {
        entries.count
    }

    /// Messages waiting for their first attempt or a retry.
    public var sendingCount: Int {
        entries.filter { entry in
            switch entry.status {
            case .queued, .sending: return true
            case .sent, .failed: return false
            }
        }.count
    }

    /// Messages the server refused for good.
    public var failedEntries: [OutboxEntry] {
        entries.filter { entry in
            switch entry.status {
            case .failed: return true
            case .queued, .sending, .sent: return false
            }
        }
    }

    /// The selected entry, if it still waits.
    public var selected: OutboxEntry? {
        entries.first { $0.id == selectedID }
    }

    /// Read the Outbox again off the main thread (keeps the old entries when
    /// that fails), then the names of messages not read yet.
    public func refresh() async {
        guard !pinned else {
            return
        }
        let service: MailService = self.service
        guard let loaded = try? await Background.run({ try service.waitingOutbox() }) else {
            return
        }
        apply(loaded)
        let missing: [Int64] = loaded.map(\.id).filter { summaries[$0] == nil }
        guard !missing.isEmpty else {
            return
        }
        let read: [Int64: OutgoingSummary] = (try? await Background.run { () throws -> [Int64: OutgoingSummary] in
            var result: [Int64: OutgoingSummary] = [:]
            for id in missing {
                if let message = try service.outgoingMessage(outboxId: id) {
                    result[id] = OutgoingSummary(people: message.to + message.cc, bcc: message.bcc, attachments: message.attachments)
                }
            }
            return result
        }) ?? [:]
        summaries.merge(read) { _, new in new }
    }

    /// What to say for assistive technology when the Outbox is read again:
    /// one line for each message that has just failed (it was not failed,
    /// or not there, before).
    ///
    /// - Parameters:
    ///   - old: The entries before.
    ///   - new: The entries now.
    /// - Returns: The lines, in the order of `new`.
    static func failureAnnouncements(old: [OutboxEntry], new: [OutboxEntry]) -> [String] {
        let failedBefore: Set<Int64> = Set(old.filter(Self.isFailed).map(\.id))
        return new.filter { Self.isFailed($0) && !failedBefore.contains($0.id) }.map { entry in
            let subject: String = entry.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            return subject.isEmpty ? "Message not sent" : "Message not sent: \(subject)"
        }
    }

    /// Whether the server refused the message for good.
    ///
    /// - Parameter entry: The Outbox entry.
    /// - Returns: Whether its status is failed.
    private static func isFailed(_ entry: OutboxEntry) -> Bool {
        switch entry.status {
        case .failed:
            return true
        case .queued, .sending, .sent:
            return false
        }
    }

    /// Take new entries, keeping or moving the selection.
    ///
    /// - Parameter loaded: The entries, newest first.
    func apply(_ loaded: [OutboxEntry]) {
        if let selectedID, !loaded.contains(where: { $0.id == selectedID }) {
            // The selected message left: select the one that followed it.
            let old: [Int64] = entries.map(\.id)
            let after: [Int64] = old.firstIndex(of: selectedID).map { Array(old[($0 + 1)...]) } ?? []
            self.selectedID = after.first { id in loaded.contains { $0.id == id } }
        }
        for text in Self.failureAnnouncements(old: entries, new: loaded) {
            Announcer.say(text)
        }
        entries = loaded
        let present: Set<Int64> = Set(loaded.map(\.id))
        summaries = summaries.filter { present.contains($0.key) }
    }

    /// Select a message (or none).
    ///
    /// - Parameter id: The outbox id.
    public func select(_ id: Int64?) {
        selectedID = id.flatMap { id in entries.contains { $0.id == id } ? id : nil }
    }

    /// Move the selection (`j` +1, `k` -1); from none, `j` selects the first.
    ///
    /// - Parameter delta: Rows to move.
    public func move(_ delta: Int) {
        guard !entries.isEmpty else {
            return
        }
        guard let current = entries.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = delta >= 0 ? entries.first?.id : entries.last?.id
            return
        }
        selectedID = entries[min(max(current + delta, 0), entries.count - 1)].id
    }

    /// Development snapshots only: show these entries and names (nothing is read).
    ///
    /// - Parameters:
    ///   - entries: The entries.
    ///   - summaries: Their names and attachments.
    ///   - selected: The selected entry.
    func showForSnapshot(_ entries: [OutboxEntry], summaries: [Int64: OutgoingSummary], selected: Int64?) {
        pinned = true
        self.entries = entries
        self.summaries = summaries
        self.selectedID = selected
    }
}
