import Foundation
import Observation
import RimuCore

/// One mail tab: a conversation in its own reader, shown exactly as the
/// mailbox tab's reading pane shows one (earlier messages collapsed, the
/// first unread or the chosen message expanded, the same expand, collapse,
/// `n`/`p` and mark-read behaviour).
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
    ///   - shownQuotes: How many levels of quoted messages a mail shows
    ///     when it is opened (the General preference).
    ///   - translationTarget: The language mail is translated into (the
    ///     Translation preference); `nil` when this build cannot translate.
    ///   - alwaysTranslated: The languages whose mail opens translated.
    ///   - simplifies: Whether a message is shown simplified.
    public init(
        row: MessageRow, service: MailService, shownQuotes: @escaping @MainActor () -> ShownQuotes = { .none },
        translationTarget: @escaping @MainActor () -> String? = { nil },
        alwaysTranslated: @escaping @MainActor () -> [String] = { [] },
        simplifies: @escaping @MainActor (UInt64) -> Bool = { _ in false }
    ) {
        self.rowID = row.id
        self.threadID = row.threadId
        self.reader = ReaderModel(
            service: service, shownQuotes: shownQuotes, translationTarget: translationTarget,
            alwaysTranslated: alwaysTranslated, simplifies: simplifies)
    }

    /// The tab's title: the conversation's subject as its row gives it.
    public var title: String {
        reader.state.row.map(MessageFormatting.subject(of:)) ?? ""
    }

    /// Show the row's conversation.
    ///
    /// - Parameters:
    ///   - row: The list row the tab was opened from.
    ///   - hit: For a search hit, the message to expand (the hit); `nil` for a
    ///     conversation row, which expands the first unread or the newest.
    ///   - highlight: The words of the search the row was opened from, to
    ///     show highlighted; `nil` for none.
    /// - Returns: The messages expanded, to be marked read.
    @discardableResult
    public func load(_ row: MessageRow, expanding hit: UInt64?, highlight: SearchHighlight? = nil) async -> [MessageRow] {
        await reader.show(row, conversation: true, expanding: hit, highlight: highlight)
    }
}
