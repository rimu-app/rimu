import Foundation

/// The "More" menu of a message's sender row: open for one message at a
/// time. Esc, a click away, a chosen line, another conversation or an empty
/// reader close it, and so does collapsing the message or opening a popover
/// of the reader.
extension ReaderModel {
    /// The lines of a "More" menu now. While the conversation's messages are
    /// not known, only what is about the one message is offered.
    private var messageMenuEntries: [MessageMenuEntry] {
        MessageMenu.entries(messageCount: newestMessageID == nil ? 1 : state.messages.count)
    }

    /// Open a message's "More" menu with its first line highlighted, or close
    /// it when it is the one open (a click on the button). Another message's
    /// menu closes, and so does any popover of the reader.
    ///
    /// - Parameter messageID: The message whose button was clicked.
    public func toggleMessageMenu(for messageID: UInt64) {
        messageMenu =
            messageMenu?.messageID == messageID
            ? nil
            : MessageMenuState(messageID: messageID, entries: messageMenuEntries)
        trackersPopover = nil
        whyPopover = nil
        signingPopover = nil
        encryptionPopover = nil
        remoteContentPopover = nil
        unsubscribePopover = nil
        translationMenu = nil
        inviteMenu = nil
    }

    /// Close the "More" menu (Esc, a click outside it, a chosen line).
    public func closeMessageMenu() {
        messageMenu = nil
    }

    /// Highlight a line of the "More" menu (the pointer is over it).
    ///
    /// - Parameter index: The line; a separator is left alone.
    public func highlightMessageMenu(_ index: Int) {
        guard let menu = messageMenu, menu.entries.indices.contains(index), menu.entries[index] != .separator else {
            return
        }
        messageMenu?.highlighted = index
    }

    /// Move the highlight of the "More" menu (Up, Down).
    ///
    /// - Parameter delta: +1 for Down, -1 for Up.
    public func moveMessageMenuHighlight(by delta: Int) {
        guard let menu = messageMenu else {
            return
        }
        messageMenu?.highlighted = MessageMenu.highlight(after: menu.highlighted, by: delta, in: menu.entries)
    }

    /// Have the "More" menu follow the conversation: its lines are those for
    /// the messages there now, with the highlight on the same one. It closes
    /// once its message is collapsed or gone, or its highlighted line is.
    /// Called when the messages change or become known or unknown.
    func updateMessageMenu() {
        guard let menu = messageMenu else {
            return
        }
        guard state.messages.contains(where: { $0.id == menu.messageID && $0.isExpanded }) else {
            messageMenu = nil
            return
        }
        let entries: [MessageMenuEntry] = messageMenuEntries
        guard entries != menu.entries else {
            return
        }
        messageMenu = menu.highlightedItem.flatMap { entries.firstIndex(of: .item($0)) }.map {
            MessageMenuState(messageID: menu.messageID, entries: entries, highlighted: $0)
        }
    }
}
