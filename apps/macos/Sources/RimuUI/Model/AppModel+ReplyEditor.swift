import Foundation
import RimuCore

/// Replies and forwards in the editor chosen in Settings › General ("Reply
/// and forward in"). The quick reply's own code (`openQuickReply`) decides
/// what is written, whichever editor shows it; here is what a compose window
/// needs besides.
extension AppModel {
    /// Whether replies and forwards are written in a compose window.
    var repliesInWindow: Bool {
        switch general.replyEditor {
        case .quickReply:
            return false
        case .fullEditor, .zen:
            return true
        }
    }

    /// Show a reply or forward that is ready to be written, in the chosen
    /// editor: its box opens, or its draft moves into a window.
    ///
    /// - Parameter quick: The quick reply, in its reader or in none yet.
    func present(_ quick: QuickReplyModel) {
        guard repliesInWindow else {
            showBox(quick)
            return
        }
        quick.compose.initialFocus = quick.takesRecipientFirst ? .to : .body
        quick.compose.answerMode = quick.mode
        showAnswerInWindow(quick.compose)
    }

    /// Show a reply or forward in its compose window. One that has a window
    /// comes forward as it is; else the window opens in Zen or not, as chosen.
    /// With the quick reply chosen Zen is left alone.
    ///
    /// - Parameter editor: The draft's editor.
    func showAnswerInWindow(_ editor: ComposeModel) {
        let hasWindow: Bool =
            compose.model(for: editor.id) != nil && !compose.isKept(editor.id) && !compose.isClosing(editor.id)
        if !hasWindow {
            switch general.replyEditor {
            case .quickReply:
                break
            case .fullEditor:
                editor.setZen(false)
            case .zen:
                editor.setZen(true)
            }
        }
        showInWindow(editor)
    }

    /// The reply or forward of one of some messages that is with the compose
    /// center: in a window, or closed with text that could not be saved. The
    /// drafts list may not know it yet. A forward is found for a forward and
    /// a reply for a reply. One that holds something of the user's is found
    /// for another message or mode too, after one of the message itself; an
    /// untouched one only when it is just what was asked for.
    ///
    /// - Parameters:
    ///   - messageIDs: The messages.
    ///   - mode: How the message is to be answered.
    ///   - target: The message to answer.
    /// - Returns: The editor, the newest one of several.
    func answerInWindow(among messageIDs: Set<UInt64>, mode: QuickReplyMode, target: UInt64) -> ComposeModel? {
        let answers: [ComposeModel] = compose.inOrderMade(Array(compose.models.values)).filter { editor in
            editor.phase == .editing && !editor.isDiscarded && editor.answeredMessage.map(messageIDs.contains) == true
                && editor.isForward == (mode == .forward)
                && editor.savedDraftID.map(compose.isQueueing) != true
        }
        let begun: [ComposeModel] = answers.filter { $0.savedDraftID != nil || !$0.isUntouched }
        return begun.last { $0.answeredMessage == target } ?? begun.last
            ?? answers.last { $0.answerMode == mode && $0.answeredMessage == target }
    }

    /// The saved draft that goes on when a conversation is answered in a
    /// window: its newest reply for a reply, its newest forward for a
    /// forward, else the newest one of the other kind, which is changed to
    /// what was asked for. One of the other kind that is in a window stays as it is.
    ///
    /// - Parameters:
    ///   - threadID: The conversation.
    ///   - isForward: Whether a forward was asked for.
    /// - Returns: The draft, or `nil`.
    func savedAnswerEntry(threadID: Int64, isForward: Bool) -> DraftEntry? {
        savedAnswer(threadID: threadID, isForward: isForward)
            ?? savedAnswer(threadID: threadID, isForward: !isForward).flatMap { entry in
                compose.models.values.contains { $0.savedDraftID == entry.id } ? nil : entry
            }
    }

    /// The newest saved reply, or the newest saved forward, of a conversation.
    ///
    /// - Parameters:
    ///   - threadID: The conversation.
    ///   - isForward: Whether the forward is wanted.
    /// - Returns: The draft, or `nil`.
    func savedAnswer(threadID: Int64, isForward: Bool) -> DraftEntry? {
        drafts.first { isForward ? $0.forwardThreadId == threadID : $0.replyThreadId == threadID }
    }

    /// Go on with the reply or forward already begun for a message of the
    /// list, whose conversation is not open. A reply goes on with the
    /// conversation's reply, a forward with a forward of that message. It
    /// opens as it is, so what was typed goes into it only when that is what
    /// was asked for (`isAskedForAsItIs`): it may be to other people than the
    /// Reply or Reply All chosen now.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - mode: How it is to be answered.
    ///   - resumes: Whether a reply is asked for as it is (`r`).
    /// - Returns: `false` when none was begun, or replies are written in the
    ///   quick reply: a new one is to be opened.
    func continueAnswer(to id: UInt64, mode: QuickReplyMode, resumes: Bool = false) async -> Bool {
        guard repliesInWindow else {
            return false
        }
        let row: MessageRow? = listedRow(of: id)
        let messages: Set<UInt64> =
            switch mode {
            case .reply, .replyAll: Set([id] + (row.map { [$0.id] + list.children(of: $0.id).map(\.id) } ?? []))
            case .forward: [id]
            }
        // One in a window may not be saved, or not listed, yet.
        if let editor = answerInWindow(among: messages, mode: mode, target: id) {
            if editor.answeredMessage != id || !isAskedForAsItIs(editor, by: resumes ? nil : mode) {
                editors.opensAnother()
            }
            showAnswerInWindow(editor)
            return true
        }
        let thread: Int64? = row?.threadId
        let begun: DraftEntry? = drafts.first { entry in
            guard !compose.isGone(entry.id) else {
                return false
            }
            switch mode {
            case .reply, .replyAll:
                return entry.inReplyTo == id || (thread != nil && entry.replyThreadId == thread)
            case .forward:
                return entry.forwardOf == id
            }
        }
        guard let begun else {
            return false
        }
        let isAskedFor: Bool =
            switch mode {
            case .reply, .replyAll:
                isAskedForAsItIs(begun, by: resumes ? nil : mode)
                    && (begun.inReplyTo == id || list.rows.contains { $0.id == id })
            case .forward: true
            }
        if !isAskedFor {
            editors.opensAnother()
        }
        await openBegunAnswer(begun.id)
        return true
    }

    /// Whether a reply or forward in a window is what a command asked for, so
    /// that it gets what was typed. One begun can be to other people than a
    /// Reply or Reply All given now, and does not say so.
    ///
    /// - Parameters:
    ///   - editor: The draft's editor.
    ///   - mode: How the message is to be answered; `nil` to resume the reply as it is (`r`).
    /// - Returns: For a reply, whether nothing was done in it yet.
    func isAskedForAsItIs(_ editor: ComposeModel, by mode: QuickReplyMode?) -> Bool {
        switch mode {
        case nil:
            return true
        case .forward:
            return editor.isForward
        case .reply, .replyAll:
            return editor.isUntouched && editor.savedDraftID == nil
        }
    }

    /// The same for one that is saved and has no window: a saved reply is
    /// never what Reply or Reply All asks for.
    ///
    /// - Parameters:
    ///   - entry: The saved draft.
    ///   - mode: How the message is to be answered; `nil` to resume the reply as it is (`r`).
    /// - Returns: Whether it gets what was typed.
    func isAskedForAsItIs(_ entry: DraftEntry, by mode: QuickReplyMode?) -> Bool {
        switch mode {
        case nil:
            return true
        case .forward:
            return entry.forwardOf != nil
        case .reply, .replyAll:
            return false
        }
    }

    /// Open a new reply or forward of a message of the list in a compose window.
    ///
    /// - Parameters:
    ///   - info: The core's draft.
    ///   - mode: How it answers.
    ///   - id: The message.
    func openAnswer(_ info: DraftInfo, mode: QuickReplyMode, of id: UInt64) {
        let draft: ComposeDraft = ComposeDraft.answering(
            info, signature: signature(of: info.accountId, for: mode.kind, originalApart: info.quoted != nil))
        let model: ComposeModel = makeComposeModel(
            repliesInWindow ? QuickReplyModel.committingRecipients(draft) : draft, focus: Self.composeFocus(for: mode))
        model.answerMode = mode
        if mode == .forward, repliesInWindow || info.answersEncrypted {
            // Saved with its link, the draft is found again as the message's
            // forward, and is still known to answer encrypted mail.
            model.forwardOf = id
        }
        showAnswerInWindow(model)
    }

    /// The row of the list that shows a message, as itself or under it.
    ///
    /// - Parameter id: The message.
    /// - Returns: The row, or `nil` when the list does not show the message.
    private func listedRow(of id: UInt64) -> MessageRow? {
        list.rows.first { $0.id == id }
            ?? list.rows.first { row in list.children(of: row.id).contains { $0.id == id } }
    }
}
