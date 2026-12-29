import Foundation

/// Choosing a line of a message's "More" menu.
extension AppModel {
    /// Carry out a line of a reader's open "More" menu and close the menu.
    /// The line acts on the menu's message, also when a reply would answer
    /// another one.
    ///
    /// - Parameters:
    ///   - item: The line; one the menu does not show does nothing.
    ///   - shown: The reader whose menu it is.
    /// - Returns: The task.
    @discardableResult
    func startMessageMenu(_ item: MessageMenuItem, in shown: ReaderModel) -> Task<Void, Never> {
        guard let menu = shown.messageMenu, menu.entries.contains(.item(item)), acceptsClick(in: shown) else {
            return Task {}
        }
        // Taken now: another conversation may be shown when the task runs.
        let open: OpenTarget? = openTarget(for: menu.messageID, in: shown)
        shown.closeMessageMenu()
        guard let open else {
            return Task {}
        }
        let copy: MarkdownCopyRequest? = item.command.copiesMarkdown ? requestMarkdownCopy() : nil
        return Task { await carryOut(item, on: open, as: copy) }
    }

    /// Do what a line of the menu says.
    ///
    /// - Parameters:
    ///   - item: The line.
    ///   - open: The menu's message with its conversation.
    ///   - copy: The request to copy, for a line that copies.
    private func carryOut(_ item: MessageMenuItem, on open: OpenTarget, as copy: MarkdownCopyRequest?) async {
        switch item {
        case .copyMessage:
            await copyMarkdown(.message, of: open, for: copy)
        case .copyConversation:
            await copyMarkdown(.conversation, of: open, for: copy)
        case .print:
            await printOpen(.message, of: open)
        case .saveMessage:
            await saveMessage(id: open.message.id, subject: open.message.subject)
        case .showHeaders:
            await showSource(of: open.message, view: .headers)
        case .showRawMessage:
            await showSource(of: open.message, view: .raw)
        }
    }
}
