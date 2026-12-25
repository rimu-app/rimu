import RimuCore

/// Find in message (`⌘F`, `⌘G`, `⇧⌘G`): which reading pane the commands and
/// the find field's keys are about.
extension AppModel {
    /// Shown when there is no find bar to go on in.
    static let nothingToFind: String = "Find in a message first"

    /// Why Find in Message cannot run now: no conversation is on screen in a
    /// reading pane, or the window in front shows a message's source, which
    /// has a find bar of its own.
    var findUnavailableReason: String? {
        if detached == nil, bulkTargets != nil {
            return "Not for several conversations"
        }
        guard sources.focused == nil, detached != nil || list.source != .outbox else {
            return "Open a message first"
        }
        switch activeReader.state {
        case .thread:
            return nil
        case .empty, .loading, .failed:
            return "Open a message first"
        }
    }

    /// The open find bar of the reading pane in front, if any.
    var openFind: FindInMessageModel? {
        let find: FindInMessageModel = activeReader.find
        return find.isOpen && findUnavailableReason == nil ? find : nil
    }

    /// The find bar Esc closes now: the open one, unless the keyboard is in
    /// the search field or the sidebar lies over the pane, which Esc is for then.
    var findToLeave: FindInMessageModel? {
        searchFieldFocused || columns.showsSidebarOverList && messageWindows.focused == nil ? nil : openFind
    }

    /// Whether the find field takes typing keys now.
    var findOwnsTyping: Bool {
        activeReader.find.isOpen && activeReader.find.isFieldFocused
    }

    /// Show the find bar over the reading pane in front, or put the
    /// keyboard back into its field.
    func findInMessage() {
        if findUnavailableReason == nil {
            activeReader.find.open()
        }
    }

    /// Carry out one of the find field's keys.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the field itself has no use for them.
    func handleFindKey(_ key: FindKey) -> Bool {
        let find: FindInMessageModel = activeReader.find
        switch key {
        case .next:
            Task { await find.step(by: 1) }
        case .previous:
            Task { await find.step(by: -1) }
        case .close:
            leaveFind(find)
        }
        return true
    }

    /// Close a find bar and give the keyboard back to the window.
    ///
    /// - Parameter find: The bar.
    func leaveFind(_ find: FindInMessageModel) {
        let hadKeyboard: Bool = find.isFieldFocused
        find.close()
        if hadKeyboard, messageWindows.focused == nil {
            focusRequest = .list
        }
    }
}
