import Foundation
import Observation
import ShideCore

/// One quick reply under a conversation (Figma "Quick reply"): the
/// `ComposeModel` that saves, sends and undoes it exactly as a compose
/// window would, plus what the box adds: the mode, the message answered,
/// the user's part of the text (`QuickReplyText`) and whether the box is open.
@MainActor
@Observable
public final class QuickReplyModel {
    /// The draft behind the box (recipients, From, attachments, saving, sending).
    public let compose: ComposeModel
    /// The conversation the reply belongs to.
    public let threadID: Int64
    /// How it answers.
    public private(set) var mode: QuickReplyMode
    /// The message answered.
    public private(set) var targetID: UInt64
    /// The conversation's newest message.
    public internal(set) var newestID: UInt64
    /// What the user typed in the box (the text above the tail).
    public private(set) var userText: String
    /// The core's reply or forward Markdown for the target and mode.
    public private(set) var original: String
    /// Whether the box is open (Focused) rather than the idle row.
    public private(set) var isOpen: Bool
    /// Whether the draft ends with the generated tail (false for a restored
    /// draft whose quote was edited in the full editor: the box then edits it all).
    public private(set) var hasTail: Bool
    /// Bumped whenever the body should take the keyboard.
    public private(set) var focusRequests: Int = 0
    /// Attachments that came with the core's draft (a forward's originals),
    /// replaced when the mode or target changes; the user's own stay.
    @ObservationIgnored private var coreAttachmentIDs: Set<UUID>

    /// Create a quick reply over a compose model whose Markdown is
    /// `userText` followed by the tail for `original`.
    ///
    /// - Parameters:
    ///   - compose: The draft.
    ///   - threadID: The conversation.
    ///   - mode: How it answers.
    ///   - targetID: The message answered.
    ///   - newestID: The conversation's newest message.
    ///   - original: The core's Markdown for the target and mode.
    ///   - userText: What the box shows.
    ///   - isOpen: Whether the box starts open.
    ///   - hasTail: Whether the draft ends with the generated tail.
    public init(
        compose: ComposeModel, threadID: Int64, mode: QuickReplyMode, targetID: UInt64, newestID: UInt64,
        original: String, userText: String, isOpen: Bool, hasTail: Bool = true
    ) {
        self.hasTail = hasTail
        self.compose = compose
        self.threadID = threadID
        self.mode = mode
        self.targetID = targetID
        self.newestID = newestID
        self.original = original
        self.userText = userText
        self.isOpen = isOpen
        self.coreAttachmentIDs = Set(compose.draft.attachments.map(\.id))
        if isOpen {
            focusRequests = 1
        }
    }

    /// A core draft with its recipients finished, so the box shows them all
    /// as chips (the compose window leaves the last one in its input).
    ///
    /// - Parameter draft: The draft.
    /// - Returns: The draft with ", " after non-empty To and Cc.
    public static func committingRecipients(_ draft: ComposeDraft) -> ComposeDraft {
        var draft: ComposeDraft = draft
        draft.to = committed(draft.to)
        draft.cc = committed(draft.cc)
        return draft
    }

    /// An address list with its last entry finished.
    ///
    /// - Parameter text: The field text.
    /// - Returns: The text followed by ", " unless it is empty or already finished.
    private static func committed(_ text: String) -> String {
        RecipientTokens.trailing(text).isEmpty ? text : text + ", "
    }

    /// The generated text after the user's part, for the current account's signature.
    public var tail: String {
        hasTail ? QuickReplyText.tail(original: original, signature: compose.account?.signature ?? "") : ""
    }

    /// Whether the box answers a message other than the newest (the context row shows).
    public var isEarlier: Bool {
        targetID != newestID
    }

    /// Whether "Signature added on send" shows: the sending account has a signature.
    public var showsSignatureNote: Bool {
        !(compose.account?.signature ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the reply is still being written (not sending or sent).
    public var isEditing: Bool {
        switch compose.phase {
        case .editing:
            return true
        case .sending, .sent:
            return false
        }
    }

    /// The first line of the user's text, for the idle row of a closed box.
    public var firstLine: String? {
        isEditing ? QuickReplyText.firstLine(of: userText) : nil
    }

    /// Change the user's text; the draft gets it followed by the tail.
    ///
    /// - Parameter text: The box's text.
    public func setUserText(_ text: String) {
        userText = text
        rejoin()
    }

    /// Open the box and give the body the keyboard.
    public func open() {
        isOpen = true
        focusRequests += 1
    }

    /// Close the box to the idle row (the text stays; the caller saves it).
    public func close() {
        isOpen = false
    }

    /// Send from another address (the From menu); another account's
    /// signature replaces the old one in the tail.
    ///
    /// - Parameters:
    ///   - accountID: The address's account.
    ///   - email: The address.
    public func chooseFrom(accountID: Int64, email: String) {
        compose.chooseFrom(accountID: accountID, email: email)
        rejoin()
    }

    /// Answer in another mode or another message: recipients, subject and
    /// the original come from the core's new draft; the user's text, the
    /// sending address and the user's own attachments stay.
    ///
    /// - Parameters:
    ///   - info: The core's reply or forward draft.
    ///   - mode: The new mode.
    ///   - targetID: The message answered.
    public func retarget(_ info: DraftInfo, mode: QuickReplyMode, targetID: UInt64) {
        self.mode = mode
        self.targetID = targetID
        original = info.markdown
        hasTail = true
        let fresh: ComposeDraft = Self.committingRecipients(ComposeDraft(info: info))
        let own: [ComposeAttachment] = compose.draft.attachments.filter { !coreAttachmentIDs.contains($0.id) }
        coreAttachmentIDs = Set(fresh.attachments.map(\.id))
        var draft: ComposeDraft = compose.draft
        draft.to = fresh.to
        draft.cc = fresh.cc
        draft.bcc = fresh.bcc
        draft.subject = fresh.subject
        draft.inReplyTo = fresh.inReplyTo
        draft.attachments = fresh.attachments + own
        draft.markdown = QuickReplyText.join(user: userText, tail: tail)
        compose.draft = draft
    }

    /// Remove an attachment; an inline image's references leave the box's text too.
    ///
    /// - Parameter id: The attachment.
    public func removeAttachment(_ id: UUID) {
        compose.removeAttachment(id)
        if let user = QuickReplyText.userPart(of: compose.draft.markdown, tail: tail) {
            userText = user
        }
    }

    /// Put the user's text and the tail for the current account back into
    /// the draft (after the From menu changed the account by keyboard).
    public func syncTail() {
        rejoin()
    }

    /// Put the user's text and the current tail back into the draft.
    private func rejoin() {
        compose.setMarkdown(QuickReplyText.join(user: userText, tail: tail))
    }
}
