/// How often the user chose something in the main window. A choice counts with
/// its click or key, or when a key that waited for others begins; what a
/// command does by itself later, also in front of the user, does not. Whatever is to
/// move the cursor, the reading pane or the tab in front after a wait
/// compares the count with that of its own click or key, and leaves them
/// alone when they differ.
struct UserChoices: Equatable {
    /// What was chosen.
    enum Kind: CaseIterable {
        /// What the list shows, or where its cursor or selection is: a row, a
        /// step of the cursor, a mailbox, a filter, a search.
        case list
        /// Only what is in front or read there: a tab, a row to open in one,
        /// a message of a conversation.
        case front
    }

    /// Every choice: what comes in front goes by it.
    private(set) var all: Int = 0
    /// The choices of `Kind.list`: where Undo puts the cursor goes by them. A
    /// tab chosen after Undo says nothing about the list behind it.
    private(set) var inList: Int = 0

    /// Count a choice.
    ///
    /// - Parameter kind: What was chosen.
    mutating func note(_ kind: Kind) {
        all += 1
        switch kind {
        case .list:
            inList += 1
        case .front:
            break
        }
    }
}

/// What was chosen last when a Spotlight result was picked, whose message has
/// to be looked up first: it does not come in front of what was chosen after it.
struct SpotlightMark {
    /// `UserChoices.all` of the main window then.
    let choices: Int
    /// The message windows then, with their `ReaderModel.choices`: each has
    /// its own keyboard, so what is chosen there is not counted for the main window.
    let windows: [(reader: ReaderModel, choices: Int)]
}

extension AppModel {
    /// Count something the user chose now in the main window. Within a
    /// command's turn nothing is counted, nor for one that goes on in a
    /// place left since: that was with its key or click.
    ///
    /// - Parameter kind: What was chosen.
    func noteChoice(_ kind: UserChoices.Kind) {
        if CommandTurn.Scope.current == nil, WindowPlace.left == nil {
            choices.note(kind)
            compose.stopExpectingKeyboard()
        }
    }

    /// Count a message chosen in a conversation, unless that is in a window of its own.
    ///
    /// - Parameter shown: The conversation's reader.
    func noteChoice(in shown: ReaderModel) {
        if !messageWindows.windows.contains(where: { $0.reader === shown }) {
            noteChoice(.front)
        }
    }

    /// Count the pick of a Spotlight result, and note what is chosen now.
    ///
    /// - Returns: The mark for `isLatestChoice`.
    func markPick() -> SpotlightMark {
        noteChoice(.front)
        return SpotlightMark(
            choices: choices.all, windows: messageWindows.windows.map { ($0.reader, $0.reader.choices) })
    }

    /// Whether nothing was chosen since a Spotlight result was picked, in the
    /// main window or in a conversation in a window of its own.
    ///
    /// - Parameter mark: The mark made then.
    /// - Returns: `false` when a later choice has to stand.
    func isLatestChoice(_ mark: SpotlightMark) -> Bool {
        mark.choices == choices.all && mark.windows.allSatisfy { $0.choices == $0.reader.choices }
    }
}
