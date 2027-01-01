import Foundation
import RimuCore

/// How a quick reply answers: the Figma "Quick reply" mode button's three modes.
public enum QuickReplyMode: CaseIterable, Sendable {
    /// The kind of mail the mode writes, for the account's signature choices.
    public var kind: DraftKind {
        switch self {
        case .reply, .replyAll:
            return .reply
        case .forward:
            return .forward
        }
    }

    /// How the core calls this way to answer (`MailService.encryptedOriginal`).
    var answerKind: AnswerKind {
        switch self {
        case .reply, .replyAll:
            return .reply
        case .forward:
            return .forward
        }
    }

    /// Reply to the sender.
    case reply
    /// Reply to everyone.
    case replyAll
    /// Forward (To starts empty).
    case forward

    /// The mode button's label.
    public var label: String {
        switch self {
        case .reply:
            return "Reply"
        case .replyAll:
            return "Reply all"
        case .forward:
            return "Forward"
        }
    }

    /// The mode's key in the main window in a preset, shown as its keycap in the mode menu.
    ///
    /// - Parameter preset: The preset in use.
    /// - Returns: The key cap text.
    public func key(in preset: KeymapPreset) -> String {
        switch self {
        case .reply: return MailCommand.reply.keycap(in: preset)
        case .replyAll: return MailCommand.replyAll.keycap(in: preset)
        case .forward: return MailCommand.forward.keycap(in: preset)
        }
    }

    /// The mode's key in the main window with the Gmail keys.
    public var key: String {
        switch self {
        case .reply:
            return "r"
        case .replyAll:
            return "a"
        case .forward:
            return "f"
        }
    }
}

/// The split between what the quick-reply box edits and the rest of the
/// message, so a quick reply saves, reopens in compose and sends exactly as
/// a reply written in the compose window.
///
/// The full Markdown is the user's text followed by the tail that
/// `ComposeDraft.answering` generates: the core's empty typing lines, the
/// signature block and the quoted (or forwarded) original. The box shows and
/// edits only the user's part; the tail is regenerated from the core's text
/// and the sending account's signature. A saved draft splits back when it
/// still ends with that exact tail; otherwise (the tail was edited in the
/// full editor) the whole text is the user's part and the tail is empty.
public enum QuickReplyText {
    /// The tail after the user's text.
    ///
    /// - Parameters:
    ///   - original: The core's reply or forward Markdown (empty lines, then the original).
    ///   - signature: What to write for the sending account's signature.
    /// - Returns: The text `ComposeDraft.answering` would start the draft with.
    public static func tail(original: String, signature: DraftSignature) -> String {
        ComposeDraft.placing(signature, in: original)
    }

    /// The full Markdown for the user's text and a tail.
    ///
    /// - Parameters:
    ///   - user: What the user typed in the box.
    ///   - tail: The generated tail.
    /// - Returns: The message's Markdown, as the full editor would show it.
    public static func join(user: String, tail: String) -> String {
        user + tail
    }

    /// The user's part of a saved draft's Markdown.
    ///
    /// - Parameters:
    ///   - markdown: The saved Markdown.
    ///   - tail: The tail regenerated for it.
    /// - Returns: The text before the tail, or `nil` when the Markdown does not end with it.
    public static func userPart(of markdown: String, tail: String) -> String? {
        guard !tail.isEmpty else {
            return markdown
        }
        guard markdown.hasSuffix(tail) else {
            return nil
        }
        return String(markdown.dropLast(tail.count))
    }

    /// Whether a saved reply draft is a reply or a reply all (the draft does
    /// not store it): a reply all when the people only reply all adds are
    /// all among the draft's recipients, else a reply.
    ///
    /// - Parameters:
    ///   - draft: The draft's To and Cc entries.
    ///   - reply: The To and Cc of the core's reply draft for its message.
    ///   - replyAll: The To and Cc of the core's reply-all draft.
    /// - Returns: `.replyAll` or `.reply`.
    public static func savedReplyMode(draft: [String], reply: [String], replyAll: [String]) -> QuickReplyMode {
        let names: ([String], String) -> Bool = { entries, address in
            entries.contains { SenderAddresses.same(AddressList.address(in: $0) ?? $0, address) }
        }
        let extra: [String] = replyAll.map { AddressList.address(in: $0) ?? $0 }.filter { !names(reply, $0) }
        return !extra.isEmpty && extra.allSatisfy { names(draft, $0) } ? .replyAll : .reply
    }

    /// The first line with text, for the idle box of a thread with a saved draft.
    ///
    /// - Parameter text: The draft's text (or its preview).
    /// - Returns: The first non-blank line, trimmed, or `nil` when there is none.
    public static func firstLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}
