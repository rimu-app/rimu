import Foundation

/// The wording of deleting mail for good (Figma "Trash" 662:95321, its
/// confirmation 662:95545 and the states board 662:97744).
public enum DeletionText {
    /// The link over the Trash list, the menu line and the palette entry.
    public static let emptyTrash: String = "Empty Trash…"
    /// The delete command and the menu line for mail in Trash.
    public static let deleteForGood: String = "Delete for Good…"
    /// Why nothing can be deleted yet: the mail only just arrived in Trash
    /// and the server has not confirmed the move.
    static let notConfirmed: String = "the server has not confirmed an earlier change yet"

    /// What sits left of the "Empty Trash…" link: "1,284 messages · 412 MB".
    ///
    /// - Parameters:
    ///   - messages: How many messages emptying deletes.
    ///   - bytes: Their size together.
    ///   - locale: The locale for the number.
    /// - Returns: The text.
    static func contents(messages: UInt32, bytes: UInt64, locale: Locale = .current) -> String {
        "\(counted(messages, "message", locale: locale)) · \(AttachmentFormatting.size(bytes))"
    }

    /// The confirmation's title.
    ///
    /// - Parameters:
    ///   - subject: What is deleted.
    ///   - locale: The locale for numbers.
    /// - Returns: "Empty the Trash?", "Delete this conversation for good?" and the like.
    static func title(_ subject: DeletionSubject, locale: Locale = .current) -> String {
        switch subject {
        case .trash:
            return "Empty the Trash?"
        case .messages(let count):
            return count == 1
                ? "Delete this message for good?"
                : "Delete \(number(UInt32(clamping: count), locale: locale)) messages for good?"
        case .conversations(let count):
            return count == 1
                ? "Delete this conversation for good?"
                : "Delete \(number(UInt32(clamping: count), locale: locale)) conversations for good?"
        }
    }

    /// The confirmation's second line, with the number of messages the plan deletes.
    ///
    /// - Parameters:
    ///   - subject: What is deleted.
    ///   - messages: How many messages the plan has.
    ///   - locale: The locale for numbers.
    /// - Returns: The text.
    static func body(_ subject: DeletionSubject, messages: UInt32, locale: Locale = .current) -> String {
        let counted: String = counted(messages, "message", locale: locale)
        let verb: String = messages == 1 ? "is" : "are"
        switch subject {
        case .trash:
            return "\(counted) \(verb) deleted for good, on the server too."
        case .messages(let count):
            return count == 1 ? "It is deleted on the server too." : "\(counted) \(verb) deleted on the server too."
        case .conversations(let count):
            return "\(count == 1 ? "Its" : "Their") \(counted) \(verb) deleted on the server too."
        }
    }

    /// The confirmation's red button.
    ///
    /// - Parameter subject: What is deleted.
    /// - Returns: "Empty Trash" or "Delete".
    static func confirm(_ subject: DeletionSubject) -> String {
        switch subject {
        case .trash:
            return "Empty Trash"
        case .messages, .conversations:
            return "Delete"
        }
    }

    /// The undo toast and the Activity row after the deletion, in the
    /// pattern of the other actions: "Deleted", "Deleted 3 conversations",
    /// "Deleted 1,284 messages".
    ///
    /// - Parameters:
    ///   - subject: What was deleted.
    ///   - messages: How many messages went.
    ///   - locale: The locale for numbers.
    /// - Returns: The text.
    static func done(_ subject: DeletionSubject, messages: UInt32, locale: Locale = .current) -> String {
        switch subject {
        case .trash:
            return "Deleted \(counted(messages, "message", locale: locale))"
        case .messages(1), .conversations(1):
            return "Deleted"
        case .messages(let count):
            return "Deleted \(counted(UInt32(clamping: count), "message", locale: locale))"
        case .conversations(let count):
            return "Deleted \(counted(UInt32(clamping: count), "conversation", locale: locale))"
        }
    }

    /// The notice after a failure.
    ///
    /// - Parameters:
    ///   - subject: What was to be deleted.
    ///   - reason: Why it was not.
    /// - Returns: "Empty Trash failed: …" or "Delete for Good failed: …".
    static func failed(_ subject: DeletionSubject, reason: String) -> String {
        switch subject {
        case .trash:
            return "Empty Trash failed: \(reason)"
        case .messages, .conversations:
            return "Delete for Good failed: \(reason)"
        }
    }

    /// A number with its noun: "1 message", "1,284 messages".
    ///
    /// - Parameters:
    ///   - count: The number.
    ///   - noun: The noun for one.
    ///   - locale: The locale for the number.
    /// - Returns: The text.
    private static func counted(_ count: UInt32, _ noun: String, locale: Locale) -> String {
        "\(number(count, locale: locale)) \(noun)\(count == 1 ? "" : "s")"
    }

    /// A number with its thousands separated.
    ///
    /// - Parameters:
    ///   - count: The number.
    ///   - locale: The locale.
    /// - Returns: The text.
    private static func number(_ count: UInt32, locale: Locale) -> String {
        count.formatted(.number.locale(locale))
    }
}
