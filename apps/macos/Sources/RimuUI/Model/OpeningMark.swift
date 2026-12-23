import Foundation

/// What was chosen last when a conversation was asked for whose message has
/// to be looked up first (a Spotlight result), or when a query was typed that
/// is searched for a moment later: another choice made meanwhile stands, and
/// the conversation or the results do not come in front of it.
struct OpeningMark {
    /// `AppModel.openings` then.
    let openings: Int
    /// `TabsModel.choices` then.
    let tabChoices: Int
    /// The readers of the reading pane and of each mail tab and message
    /// window then, with their `ReaderModel.choices`. What was chosen in one
    /// counts also once its tab is gone.
    let readers: [(reader: ReaderModel, choices: Int)]
}

/// Telling whether something was chosen after a conversation was asked for.
extension AppModel {
    /// Count the opening of a conversation or the typing of a query, and note
    /// what is chosen now.
    ///
    /// - Returns: The mark for `isLatestChoice`.
    func markOpening() -> OpeningMark {
        openings += 1
        return OpeningMark(
            openings: openings, tabChoices: tabs.choices,
            readers: ([reader] + conversationTabs.map(\.reader)).map { ($0, $0.choices) })
    }

    /// Whether nothing was chosen since a conversation was asked for or a
    /// query typed: none was opened, no query was typed, no tab was chosen,
    /// and in no conversation that was open a message was expanded, collapsed
    /// or moved to.
    ///
    /// - Parameter mark: The mark made then.
    /// - Returns: `false` when a later choice has to stand.
    func isLatestChoice(_ mark: OpeningMark) -> Bool {
        mark.openings == openings && mark.tabChoices == tabs.choices
            && mark.readers.allSatisfy { $0.choices == $0.reader.choices }
    }
}
