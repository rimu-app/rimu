import Foundation

/// What is on its way into the draft: files, images and templates being
/// read, and text the editor has not inserted yet. A message is not queued
/// before all of it is there, or it would go out without a file, or with
/// an image that has no place in the text.
extension ComposeModel {
    /// Why nothing was queued, after "Could not send: " or "Undo failed: ".
    static let stillAdding: String = "still adding a file or a template"

    /// The insertion the editor is to make now, or `nil`.
    public var nextInsertion: EditorInsertion? {
        insertions.next
    }

    /// Whether something is on its way into the draft.
    var isAdding: Bool {
        additionsUnderWay > 0 || !insertions.isEmpty
    }

    /// A file, an image or a template's file could not be added. The line
    /// under the text says so, and a Send or an Undo of Cancel that waits
    /// for it stops: the user decides whether the message goes without it.
    /// The line stays while others are still being added, and names each that failed.
    ///
    /// - Parameter reason: What the line says about it.
    func additionFailed(_ reason: String) {
        failureReasons.append(reason)
        let text: String = failureText(since: settledFailures) ?? reason
        attachmentNotice = text
        onAdditionFailed?(text)
    }

    /// Counts the files, images and templates' files that could not be added.
    var failedAdditions: Int {
        failureReasons.count
    }

    /// Why something could not be added since then, one line for each reason.
    ///
    /// - Parameter failures: `failedAdditions` at that time.
    /// - Returns: The lines; `nil` when nothing failed.
    func failureText(since failures: Int) -> String? {
        var lines: [String] = []
        for reason in failureReasons.dropFirst(failures) where !lines.contains(reason) {
            lines.append(reason)
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// The user goes on with the draft, having seen what could not be added:
    /// the line need not say it any longer. Not while something chosen
    /// earlier is still being added, or when no window shows the draft.
    func settleFailures() {
        if additionsUnderWay == 0, failuresWhenLeft == nil {
            settledFailures = failedAdditions
        }
    }

    /// What failed in this draft matters no more: it was sent or discarded.
    func failureNoticesEnded() {
        attachmentNoticeEnded()
        sendErrorEnded()
    }

    /// The send error is no longer shown or matters no more.
    func sendErrorEnded() {
        let ended: (@MainActor () -> Void)? = onSendErrorEnded
        onSendErrorEnded = nil
        ended?()
    }

    /// The note about an attachment is no longer shown or matters no more.
    func attachmentNoticeEnded() {
        let ended: (@MainActor () -> Void)? = onAttachmentNoticeEnded
        onAttachmentNoticeEnded = nil
        ended?()
    }

    /// Something is being read for the draft; `endAddition` ends it.
    func beginAddition() {
        settleFailures()
        additionsUnderWay += 1
        additionsBegun += 1
    }

    /// What was read is in the draft, waits for the editor, or could not be read.
    func endAddition() {
        additionsUnderWay -= 1
        additionEnded()
    }

    /// The editor made an insertion.
    ///
    /// - Parameter id: Which one.
    public func insertionHandled(_ id: UUID) {
        insertions.made(id)
        additionEnded()
    }

    /// Whether the draft is being written: not being sent, sent or discarded.
    var isEditing: Bool {
        guard !isDiscarded else {
            return false
        }
        switch phase {
        case .editing:
            return true
        case .sending, .sent:
            return false
        }
    }

    /// Whether a file, an image or a template could not be added since then
    /// and the draft is still being written, so that the user has yet to
    /// decide whether it is complete.
    ///
    /// - Parameter failures: `failedAdditions` at that time.
    /// - Returns: `true` when there was another failure.
    func hasFailedAddition(since failures: Int) -> Bool {
        isEditing && failedAdditions > failures
    }

    /// What the editor holds now, to tell whether it is still what the user chose to quit without.
    var quitVersion: QuitVersion {
        QuitVersion(revision: draftRevision, additions: additionsBegun, failedAdditions: failedAdditions, phase: phase)
    }

    /// How many failed additions the user saw or could see: all while the
    /// editor is on the screen, else those from before it left.
    var failuresSeen: Int {
        failuresWhenLeft ?? failedAdditions
    }

    /// Whether an editor that left the screen and was written cannot be let
    /// go of yet: something is still on its way into the draft, could not be
    /// added, or came while the draft was written. Not one that only its
    /// failed save keeps (`ComposeCenter.windowClosed`).
    var isUnfinishedAfterClose: Bool {
        guard isEditing else {
            return false
        }
        return isAdding || hasFailedAddition(since: failuresSeen) || (saveError == nil && holdsUnsaved && !isKeptWithoutAccount)
    }

    /// Make the insertions whose text is known when no editor shows the
    /// draft any more: at the end of the text, above the signature written there.
    func insertWithoutEditor() {
        while acceptsEdits, let insertion = nextInsertion {
            let signature: String = writtenSignature.text
            let end: String.Index =
                signature.isEmpty
                ? draft.markdown.endIndex
                : draft.markdown.range(of: ComposeDraft.signatureBlock(signature), options: .backwards)?.lowerBound
                    ?? draft.markdown.endIndex
            let before: Substring = draft.markdown[..<end]
            let separator: String = before.isEmpty || before.hasSuffix("\n\n") ? "" : before.hasSuffix("\n") ? "\n" : "\n\n"
            draft.markdown = before + separator + insertion.text + draft.markdown[end...]
            insertionHandled(insertion.id)
        }
    }

    /// How a wait for additions ended.
    enum AdditionsWait: Equatable {
        /// Everything is in the draft.
        case ended
        /// Something is still on its way.
        case stillAdding
        /// Something could not be added, for these reasons.
        case failed(String)
    }

    /// Wait until nothing is on its way into the draft.
    ///
    /// - Parameters:
    ///   - failures: `failedAdditions` when the message was asked for; the
    ///     user has not decided about a failure after that.
    ///   - limit: When to give up; `nil` for after `additionWait`.
    /// - Returns: How it ended.
    func additionsEnded(since failures: Int, until limit: ContinuousClock.Instant? = nil) async -> AdditionsWait {
        let end: ContinuousClock.Instant = limit ?? .now + additionWait
        while failedAdditions == failures {
            if !isAdding {
                return .ended
            }
            guard ContinuousClock.now < end else {
                return .stillAdding
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return .failed(failureText(since: min(failures, settledFailures)) ?? "")
    }

    /// Take back the line about a Send that stopped for an addition once there is none.
    private func additionEnded() {
        if !isAdding, sendError?.hasSuffix(Self.stillAdding) == true {
            sendError = nil
        }
    }
}
