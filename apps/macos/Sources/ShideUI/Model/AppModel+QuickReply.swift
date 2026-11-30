import Foundation
import ShideCore

/// The quick-reply box under a conversation: opening it (`r`, `a`, `f`, the
/// idle row, a message's reply button), changing its mode or target, its
/// keys, Esc (keep as a draft), `⌘O` (full editor) and sending. The draft,
/// saving, sending and undo are the compose code (`ComposeModel`).
extension AppModel {
    /// Open the shown conversation's quick reply.
    ///
    /// An open or closed reply of this conversation that is still being
    /// written comes back (in the requested mode and to the requested message
    /// when they differ); else a saved reply draft of the conversation is
    /// restored; else a new one starts from the core's reply or forward draft.
    ///
    /// - Parameters:
    ///   - mode: How to answer.
    ///   - messageID: The message to answer; `nil` for the reply target
    ///     (the focused message after `n`/`p`, else the newest expanded).
    public func openQuickReply(_ mode: QuickReplyMode, to messageID: UInt64? = nil) async {
        let reader: ReaderModel = activeReader
        guard let row = reader.state.row, let target = messageID ?? reader.replyTargetID else {
            return
        }
        let newest: UInt64 = reader.state.messages.last?.id ?? row.id
        if let existing = reader.quickReply, existing.threadID == row.threadId, existing.isEditing {
            existing.newestID = newest
            if existing.mode != mode || existing.targetID != target {
                await retargetQuickReply(existing, mode: mode, to: target)
            }
            existing.open()
            return
        }
        if let entry = drafts.first(where: { $0.replyThreadId == row.threadId }),
            let restored = await restoreQuickReply(entry, threadID: row.threadId, newest: newest)
        {
            reader.quickReply = restored
            restored.open()
            return
        }
        guard let info = await quickReplyDraft(mode, to: target) else {
            return
        }
        let draft: ComposeDraft = QuickReplyModel.committingRecipients(
            ComposeDraft.answering(info, signature: signature(of: info.accountId)))
        let model: ComposeModel = makeComposeModel(draft, focus: Self.composeFocus(for: mode))
        reader.quickReply = QuickReplyModel(
            compose: model, threadID: row.threadId, mode: mode, targetID: target, newestID: newest,
            original: info.markdown, userText: "", isOpen: true)
    }

    /// Switch the open quick reply's mode (the mode menu): recipients and
    /// subject come from the core's draft for that mode.
    ///
    /// - Parameter mode: The new mode.
    public func setQuickReplyMode(_ mode: QuickReplyMode) async {
        guard let quick = activeReader.quickReply, quick.mode != mode else {
            return
        }
        await retargetQuickReply(quick, mode: mode, to: quick.targetID)
    }

    /// "Reply to the latest instead": answer the newest message, with its recipients.
    public func replyToLatestInstead() async {
        guard let quick = activeReader.quickReply, quick.isEarlier else {
            return
        }
        await retargetQuickReply(quick, mode: quick.mode, to: quick.newestID)
    }

    /// Send the open quick reply as compose sends (signature and quote
    /// included, undo bar, delivery); the box goes back to the idle row.
    public func sendQuickReply() async {
        guard let quick = activeReader.quickReply else {
            return
        }
        if await quick.compose.send() != nil {
            quick.close()
        }
    }

    /// Esc: close the box to the idle row and save the text as a draft of
    /// the conversation, so opening it again restores it.
    public func closeQuickReply() {
        guard let quick = activeReader.quickReply else {
            return
        }
        quick.close()
        focusRequest = .list
        guard quick.compose.shouldSave else {
            return
        }
        Task { await quick.compose.saveNow() }
    }

    /// `⌘O`: move the reply into a compose window with everything it has
    /// (recipients, From, subject, text with signature and quote,
    /// attachments) and close the box.
    public func openQuickReplyInFullEditor() {
        let reader: ReaderModel = activeReader
        guard let quick = reader.quickReply else {
            return
        }
        reader.quickReply = nil
        compose.open(quick.compose)
    }

    /// A key while a field of the open box is edited.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true` when the box used it; `false` sends it on to the field.
    public func handleQuickReplyKey(_ key: QuickReplyKey) -> Bool {
        guard let quick = activeReader.quickReply, quick.isOpen else {
            return false
        }
        switch key {
        case .fullEditor:
            openQuickReplyInFullEditor()
            return true
        case .compose(.send):
            Task { await sendQuickReply() }
            return true
        case .compose(let composeKey):
            let outcome: ComposeKeyOutcome = quick.compose.handle(composeKey)
            // Return in the From menu may have switched the account and its signature.
            quick.syncTail()
            switch outcome {
            case .handled:
                return true
            case .ignored:
                return false
            case .close:
                closeQuickReply()
                return true
            }
        }
    }

    /// Whether the box takes typing keys now: it is open and the search
    /// field does not have the keyboard.
    public var quickReplyOwnsTyping: Bool {
        activeReader.quickReply?.isOpen == true && !searchFieldFocused
    }

    /// The first line of a saved reply draft of a conversation without an
    /// open quick reply, for its idle row.
    ///
    /// - Parameter threadID: The conversation.
    /// - Returns: The line, or `nil` when the conversation has no saved reply.
    public func savedQuickReplyLine(threadID: Int64) -> String? {
        drafts.first { $0.replyThreadId == threadID }.flatMap { QuickReplyText.firstLine(of: $0.preview) }
    }

    /// The quick reply whose draft is a compose model, in any reader.
    ///
    /// - Parameter composeID: The compose model's id.
    /// - Returns: The quick reply, or `nil` for a compose window's draft.
    func quickReply(composeID: UUID) -> QuickReplyModel? {
        ([reader] + tabs.tabs.map(\.reader)).compactMap(\.quickReply).first { $0.compose.id == composeID }
    }

    /// Where a new quick reply's cursor starts.
    ///
    /// - Parameter mode: The mode.
    /// - Returns: To for a forward, else the body.
    static func composeFocus(for mode: QuickReplyMode) -> ComposeFocus {
        switch mode {
        case .reply, .replyAll:
            return .body
        case .forward:
            return .to
        }
    }

    /// Fetch the core's draft for a mode and message and retarget the reply to it.
    ///
    /// - Parameters:
    ///   - quick: The quick reply.
    ///   - mode: The mode.
    ///   - target: The message answered.
    private func retargetQuickReply(_ quick: QuickReplyModel, mode: QuickReplyMode, to target: UInt64) async {
        guard let info = await quickReplyDraft(mode, to: target) else {
            return
        }
        quick.retarget(info, mode: mode, targetID: target)
    }

    /// The core's reply or forward draft; a failure shows the usual notice
    /// (a reply) or the "Couldn't start forwarding" toast with Retry.
    ///
    /// - Parameters:
    ///   - mode: The mode.
    ///   - target: The message answered.
    /// - Returns: The draft, or `nil` when the core failed.
    private func quickReplyDraft(_ mode: QuickReplyMode, to target: UInt64) async -> DraftInfo? {
        let service: MailService = self.service
        do {
            switch mode {
            case .reply:
                return try await Background.run { try service.replyDraft(messageId: target, replyAll: false) }
            case .replyAll:
                return try await Background.run { try service.replyDraft(messageId: target, replyAll: true) }
            case .forward:
                return try await Background.run { try service.forwardDraft(messageId: target) }
            }
        } catch {
            switch mode {
            case .reply, .replyAll:
                notice = "Could not start the reply: \(ErrorText.describe(error))"
            case .forward:
                showErrorToast(.forwardNotStarted) { [weak self] in await self?.openQuickReply(.forward, to: target) }
            }
            return nil
        }
    }

    /// Restore a saved reply draft of the conversation into a closed box:
    /// the box edits what is above the generated tail (`QuickReplyText`).
    ///
    /// - Parameters:
    ///   - entry: The saved draft.
    ///   - threadID: The conversation.
    ///   - newest: The conversation's newest message.
    /// - Returns: The quick reply, or `nil` when the draft could not be read.
    private func restoreQuickReply(_ entry: DraftEntry, threadID: Int64, newest: UInt64) async -> QuickReplyModel? {
        let service: MailService = self.service
        let draftID: Int64 = entry.id
        guard let info = try? await Background.run({ try service.loadDraft(draftId: draftID) }) else {
            return nil
        }
        let target: UInt64 = info.inReplyTo ?? newest
        let mode: QuickReplyMode = info.cc.isEmpty ? .reply : .replyAll
        let original: String? = try? await Background.run {
            try service.replyDraft(messageId: target, replyAll: mode == .replyAll).markdown
        }
        let tail: String = original.map { QuickReplyText.tail(original: $0, signature: signature(of: info.accountId)) } ?? ""
        let user: String? = original == nil ? nil : QuickReplyText.userPart(of: info.markdown, tail: tail)
        let model: ComposeModel = makeComposeModel(ComposeDraft(info: info), focus: .body, savedDraftID: draftID)
        return QuickReplyModel(
            compose: model, threadID: threadID, mode: mode, targetID: target, newestID: newest,
            original: original ?? "", userText: user ?? info.markdown, isOpen: false, hasTail: user != nil)
    }
}
