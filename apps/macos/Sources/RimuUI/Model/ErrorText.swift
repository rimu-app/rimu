import Foundation
import RimuCore

/// Turns errors from the core into short human-readable text.
public enum ErrorText {
    /// Describe an error without Swift type noise.
    ///
    /// - Parameter error: Any error, usually a `RimuError`.
    /// - Returns: The core's detail message, or the error's description.
    public static func describe(_ error: Error) -> String {
        guard let rimuError = error as? RimuError else {
            // Deliberate fallback for errors that are not the core's own.
            return error.localizedDescription
        }
        switch rimuError {
        case .NotFound(let message):
            return message
        case .Login(let message):
            return message
        case .Network(let message):
            return message
        case .Invalid(let message):
            return message
        case .Storage(let message):
            return message
        case .SenderChanged(let message):
            return message
        case .MailboxProtected(let message):
            return message
        case .MailboxBusy(let message):
            return message
        case .MailboxNameInvalid(_, let message):
            return message
        case .MailboxExists(let message):
            return message
        case .MailboxIntoItself(let message):
            return message
        }
    }
}
