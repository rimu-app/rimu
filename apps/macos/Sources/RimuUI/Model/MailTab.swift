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
    /// The list row the tab was first opened from; commands act on the one
    /// its reader shows, which changes when the conversation is opened again.
    public let rowID: UInt64
    /// The conversation it was opened on.
    private let openedThreadID: Int64
    /// The tab's own reader.
    public let reader: ReaderModel
    /// Counts the times somebody chose the tab or opened its conversation
    /// again: a command given here before that does not close it (`CommandPlace`).
    /// What is chosen elsewhere in the window (`UserChoices`) does not keep it.
    @ObservationIgnored var choices: Int = 0
    /// The order of the commands given in it when it is a message window
    /// (`AppModel.commandOrder` for the main window with its tabs).
    @ObservationIgnored let commandOrder: CommandOrder = CommandOrder()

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
        self.openedThreadID = row.threadId
        self.reader = ReaderModel(
            service: service, shownQuotes: shownQuotes, translationTarget: translationTarget,
            alwaysTranslated: alwaysTranslated, simplifies: simplifies)
    }

    /// The conversation shown, also once that became part of another one;
    /// opening any of its rows again shows this tab.
    public var threadID: Int64 {
        reader.knownRow?.threadId ?? openedThreadID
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
    ///   - opening: Which mailbox the conversation counts as opened from.
    ///   - isChoice: Whether it counts in `ReaderModel.choices`.
    /// - Returns: The messages expanded, to be marked read.
    @discardableResult
    public func load(
        _ row: MessageRow, expanding hit: UInt64?, highlight: SearchHighlight? = nil, opening: ReaderOpening = .ofRow,
        isChoice: Bool = true
    ) async -> [MessageRow] {
        await reader.show(
            row, conversation: true, expanding: hit, highlight: highlight, opening: opening, isChoice: isChoice)
    }
}
