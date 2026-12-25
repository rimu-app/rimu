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
    ///
    /// - Parameter reason: The line.
    func additionFailed(_ reason: String) {
        attachmentNotice = reason
        failedAdditions += 1
        lastFailedAddition = reason
        onAdditionFailed?(reason)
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
        additionsUnderWay += 1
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

    /// How a wait for additions ended.
    enum AdditionsWait: Equatable {
        /// Everything is in the draft.
        case ended
        /// Something is still on its way.
        case stillAdding
        /// Something could not be added, for this reason.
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
        return .failed(lastFailedAddition ?? "")
    }

    /// Take back the line about a Send that stopped for an addition once there is none.
    private func additionEnded() {
        if !isAdding, sendError?.hasSuffix(Self.stillAdding) == true {
            sendError = nil
        }
    }
}
