/// A place in the main window a command is given in: the mailbox tab, or one of the mail tabs.
/// A tab chosen while a command is under way ends the waiting for it when the
/// two have nothing to do with each other (`CommandOrder.chose`).
struct WindowPlace {
    /// The mail tab; `nil` for the mailbox tab, with its list and reading pane.
    let tab: MailTab?

    /// The place the current task's command was given in, for one that goes
    /// on after another tab was chosen: what it takes as its target then is
    /// what is there, not what is in front. `nil` for every other task.
    @TaskLocal static var left: WindowPlace?

    /// Whether this is the same place as another.
    ///
    /// - Parameter other: The other place.
    /// - Returns: `false` for two tabs, or a tab and the mailbox tab.
    func isSame(as other: WindowPlace) -> Bool {
        tab === other.tab
    }
}

extension AppModel {
    /// The mail tab in front, or the one the current task's command was
    /// given in (`WindowPlace.left`); `nil` for the mailbox tab.
    var frontTab: MailTab? {
        guard let left = WindowPlace.left else {
            return tabs.active
        }
        return left.tab
    }

    /// The messages the next command given at a place depends on: those of a
    /// tab's conversation, or every row of the list, as the cursor goes to the one beside it.
    ///
    /// - Parameter place: The place.
    /// - Returns: Their ids, and those of the rows that stand for them.
    func messages(at place: WindowPlace) -> Set<UInt64> {
        let shown: ReaderModel = place.tab?.reader ?? reader
        let open: Set<UInt64> = Set(shown.state.messages.map(\.id)).union(shown.state.row.map { [$0.id] } ?? [])
        return place.tab == nil ? open.union(list.rows.map(\.id)) : open
    }

    /// A tab was chosen, or the one in front closed by hand: what waits was
    /// meant for the place left, and commands from now on are about the one in front.
    func placeChosen() {
        let place: WindowPlace = WindowPlace(tab: tabs.active)
        noteChoice(.front)
        commandOrder.chose(place, showing: messages(at: place))
    }
}
