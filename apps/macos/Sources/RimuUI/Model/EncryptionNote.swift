import Foundation
import RimuCore

/// What the reader shows for an encrypted message (Figma "46 · Encrypted
/// mail"): a lock after the sender's address with a popover when Rimu
/// opened it, or a note above the empty body when it could not.
public enum EncryptionNote: Equatable, Sendable {
    /// The message was opened: the lock and the words of its popover.
    case opened(Details)
    /// The message could not be opened: the note above the body.
    case unopened(Bar)

    /// The words of the popover under the lock.
    public struct Details: Equatable, Sendable {
        /// The popover's heading in sentence case, also the lock's
        /// accessibility label; the popover shows it in capitals.
        public let title: String
        /// The popover's text ("Opened with your key.").
        public let text: String
        /// The label of the row under the text ("PGP key").
        public let label: String
        /// The row's value: the key id in groups of four, or the
        /// certificate's issuer.
        public let value: String

        /// The popover's heading as drawn, in capitals.
        public var heading: String { title.uppercased() }
    }

    /// The words of the note of a message that could not be opened.
    public struct Bar: Equatable, Sendable {
        /// The note's text ("Encrypted · no key for gleb@work.example").
        public let summary: String
        /// The link at the end, the next step; `nil` without one.
        public let link: Link?
    }

    /// The next step the note of an unopened message offers.
    public enum Link: Equatable, Sendable {
        /// "Add Key…": the settings of the account with this address.
        case addKey(address: String)
        /// "Open Keychain Access", where certificates are added.
        case openKeychainAccess

        /// The link's title.
        public var title: String {
            switch self {
            case .addKey: return "Add Key…"
            case .openKeychainAccess: return "Open Keychain Access"
            }
        }
    }

    /// Describe an encrypted message.
    ///
    /// - Parameter status: What the core found.
    public init(status: EncryptionStatus) {
        switch status {
        case .openedPgp(let keyId):
            self = .opened(
                Details(
                    title: "Encrypted", text: "Opened with your key.", label: "PGP key",
                    value: SigningNote.grouped(keyId)))
        case .openedSmime(let issuer):
            self = .opened(
                Details(title: "Encrypted", text: "Opened with your certificate.", label: "Certificate", value: issuer))
        case .noKey(let kind, let address):
            let what: String
            switch kind {
            case .pgp: what = "key"
            case .smime: what = "certificate"
            }
            // A message opened from a file belongs to no account: nothing to name.
            let summary: String = address.isEmpty ? "Encrypted · no \(what)" : "Encrypted · no \(what) for \(address)"
            let link: Link?
            switch kind {
            case .pgp: link = address.isEmpty ? nil : .addKey(address: address)
            case .smime: link = .openKeychainAccess
            }
            self = .unopened(Bar(summary: summary, link: link))
        case .damaged:
            self = .unopened(Bar(summary: "Encrypted · damaged", link: nil))
        }
    }

    /// The subject to show above an encrypted message: the one from inside
    /// the encryption, when Rimu opened the message and the list row still
    /// has the outer one (the row keeps it unless "Search encrypted mail"
    /// is on).
    ///
    /// - Parameters:
    ///   - status: What the core found, if the message is encrypted.
    ///   - inside: The subject of the message as read.
    ///   - listed: The subject of the list row.
    /// - Returns: The subject from inside, or `nil` to keep the row's.
    public static func subjectInside(status: EncryptionStatus?, inside: String, listed: String) -> String? {
        guard let status, !inside.isEmpty, inside != listed else {
            return nil
        }
        switch status {
        case .openedPgp, .openedSmime: return inside
        case .noKey, .damaged: return nil
        }
    }

    /// The popover's words, for a message that was opened.
    public var details: Details? {
        switch self {
        case .opened(let details): return details
        case .unopened: return nil
        }
    }

    /// The note's words, for a message that could not be opened.
    public var bar: Bar? {
        switch self {
        case .opened: return nil
        case .unopened(let bar): return bar
        }
    }
}
