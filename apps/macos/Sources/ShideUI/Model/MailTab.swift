import Foundation
import Observation
import ShideCore

/// One mail tab: a conversation in its own reader. It opens on one message
/// (the one the mailbox tab would expand, or the search hit) with the rest
/// summarised by the "Older messages" row; "Show thread" then shows the
/// conversation exactly as the mailbox tab's reading pane does.
@MainActor
@Observable
public final class MailTab: Identifiable {
    /// A stable identity for the tab bar.
    public let id: UUID = UUID()
    /// The list row the tab was opened from.
    public let rowID: UInt64
    /// The conversation shown; opening any of its rows again shows this tab.
    public let threadID: Int64
    /// The tab's own reader.
    public let reader: ReaderModel

    /// Create a tab for a list row; call `load(expanding:)` to fill it.
    ///
    /// - Parameters:
    ///   - row: The list row (a conversation row or a search hit).
    ///   - service: The mail core.
    public init(row: MessageRow, service: MailService) {
        self.rowID = row.id
        self.threadID = row.threadId
        self.reader = ReaderModel(service: service)
    }

    /// The tab's title: the conversation's subject as its row gives it.
    public var title: String {
        reader.state.row.map(MessageFormatting.subject(of:)) ?? ""
    }

    /// Show the row's conversation on its single message.
    ///
    /// - Parameters:
    ///   - row: The list row the tab was opened from.
    ///   - hit: For a search hit, the message to expand (the hit); `nil` for a
    ///     conversation row, which expands the first unread or the newest.
    /// - Returns: The messages expanded, to be marked read.
    @discardableResult
    public func load(_ row: MessageRow, expanding hit: UInt64?) async -> [MessageRow] {
        await reader.show(row, conversation: true, expanding: hit, singleMessage: true)
    }
}
