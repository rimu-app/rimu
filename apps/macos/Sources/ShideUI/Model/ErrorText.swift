import Foundation
import ShideCore

/// Turns errors from the core into short human-readable text.
public enum ErrorText {
    /// Describe an error without Swift type noise.
    ///
    /// - Parameter error: Any error, usually a `ShideError`.
    /// - Returns: The core's detail message, or the error's description.
    public static func describe(_ error: Error) -> String {
        guard let shideError = error as? ShideError else {
            // Deliberate fallback for errors that are not the core's own.
            return error.localizedDescription
        }
        switch shideError {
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
        }
    }
}
