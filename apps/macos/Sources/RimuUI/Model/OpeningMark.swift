import Foundation

/// What was chosen last when a conversation was asked for whose message has
/// to be looked up first (a Spotlight result): another choice made
/// meanwhile stands, and the conversation is not opened over it.
struct OpeningMark {
    /// `AppModel.openings` then.
    let openings: Int
    /// `TabsModel.choices` then.
    let tabChoices: Int
    /// `ReaderModel.choices` of each mail tab and message window then.
    let tabReaders: [UUID: Int]
    /// The reading pane's `ReaderModel.choices` then; `nil` when the
    /// mailbox tab was not shown.
    let pane: Int?
}

/// Telling whether something was chosen after a conversation was asked for.
extension AppModel {
    /// Count the opening of a conversation, and note what is chosen now.
    ///
    /// - Returns: The mark for `isLatestChoice`.
    func markOpening() -> OpeningMark {
        openings += 1
        return OpeningMark(
            openings: openings, tabChoices: tabs.choices,
            tabReaders: Dictionary(uniqueKeysWithValues: conversationTabs.map { ($0.id, $0.reader.choices) }),
            pane: tabs.active == nil ? reader.choices : nil)
    }

    /// Whether nothing was chosen since a conversation was asked for: none
    /// was opened, no tab was chosen, and in none that was open a message
    /// was expanded, collapsed or moved to.
    ///
    /// - Parameter mark: The mark made then.
    /// - Returns: `false` when a later choice has to stand.
    func isLatestChoice(_ mark: OpeningMark) -> Bool {
        mark.openings == openings && mark.tabChoices == tabs.choices && (mark.pane ?? reader.choices) == reader.choices
            && conversationTabs.allSatisfy { (mark.tabReaders[$0.id] ?? $0.reader.choices) == $0.reader.choices }
    }
}
