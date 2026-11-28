import Foundation
import Observation
import ShideCore

/// The outbox summary for the sidebar status area ("1 sending", "1 failed").
@MainActor
@Observable
public final class OutboxModel {
    /// Entries of every account, oldest first per account.
    public private(set) var entries: [OutboxEntry] = []

    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create a model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// Messages waiting to be sent.
    public var sendingCount: Int {
        entries.filter { entry in
            switch entry.status {
            case .queued: return true
            case .sent, .failed: return false
            }
        }.count
    }

    /// Messages the server refused.
    public var failedEntries: [OutboxEntry] {
        entries.filter { entry in
            switch entry.status {
            case .failed: return true
            case .queued, .sent: return false
            }
        }
    }

    /// The quiet line, e.g. "1 sending · 1 failed"; `nil` when nothing is pending.
    public var summary: String? {
        var parts: [String] = []
        if sendingCount > 0 {
            parts.append("\(sendingCount) sending")
        }
        if !failedEntries.isEmpty {
            parts.append("\(failedEntries.count) failed")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The failures with their errors, for the hover text.
    public var failureDetail: String? {
        let failed: [OutboxEntry] = failedEntries
        guard !failed.isEmpty else {
            return nil
        }
        return failed.map { entry in
            let subject: String = entry.subject.isEmpty ? "(no subject)" : entry.subject
            return "\(subject): \(entry.error ?? "refused by the server")"
        }.joined(separator: "\n")
    }

    /// Reload the outboxes of all accounts off the main thread; keeps the old
    /// entries when loading fails.
    ///
    /// - Parameter accounts: The accounts.
    public func refresh(accounts: [AccountInfo]) async {
        let service: MailService = self.service
        let ids: [Int64] = accounts.map(\.id)
        guard
            let loaded = try? await Background.run({ () throws -> [OutboxEntry] in
                try ids.flatMap { try service.outbox(accountId: $0) }
            })
        else {
            return
        }
        entries = loaded
    }
}
