import Foundation
import RimuCore

/// The words of "Copy as Markdown": the dates in the text and the toasts.
enum MarkdownCopyText {
    /// The toast when nothing could be copied.
    static let failed: String = "Could not copy the message"
    /// The toast after a message was copied that is encrypted and not opened.
    static let onlyHeader: String = "Only the header copied, the message is encrypted"

    /// A message's date as the text names it, the same on every Mac.
    ///
    /// - Parameters:
    ///   - unixSeconds: The `Date` header as Unix seconds, if any.
    ///   - timeZone: The time zone it is told in.
    /// - Returns: "27 November 2026, 18:20"; empty without a date.
    static func date(_ unixSeconds: Int64?, timeZone: TimeZone = .current) -> String {
        guard let unixSeconds else {
            return ""
        }
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMMM yyyy, HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(unixSeconds)))
    }

    /// The toast after something was copied.
    ///
    /// - Parameters:
    ///   - copied: What the core made.
    ///   - scope: What was asked for.
    /// - Returns: "Message copied as Markdown", `onlyHeader`, "5 messages
    ///   copied as Markdown" or "4 of 5 messages copied, 1 is encrypted".
    static func done(_ copied: CopiedMarkdown, scope: MarkdownScope) -> String {
        switch scope {
        case .message:
            return copied.encrypted > 0 ? onlyHeader : "Message copied as Markdown"
        case .conversation:
            guard copied.encrypted > 0 else {
                return "\(copied.messages) messages copied as Markdown"
            }
            let readable: UInt32 = copied.messages - min(copied.encrypted, copied.messages)
            let verb: String = copied.encrypted == 1 ? "is" : "are"
            return "\(readable) of \(copied.messages) messages copied, \(copied.encrypted) \(verb) encrypted"
        }
    }
}
