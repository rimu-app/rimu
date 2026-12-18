import Foundation
import RimuCore

/// What the reader shows for a signed message (Figma "45 · Signed mail"):
/// the mark after the sender's address and the words of its popover. A
/// "signature" here is the OpenPGP or S/MIME one, not the text under a mail.
public struct SigningNote: Equatable, Sendable {
    /// The mark after the sender's address.
    public enum Mark: Equatable, Sendable {
        /// `icon/seal-check` in status/success: the sender signed, and the
        /// signature holds.
        case signed
        /// `icon/seal` in text/tertiary: signed, and Rimu has no key to
        /// check it with.
        case unchecked
        /// `icon/alert` in status/danger: the signature does not vouch for
        /// this message.
        case problem
    }

    /// A row under the popover's text: a label and its value.
    public struct Row: Equatable, Identifiable, Sendable {
        /// The row's position.
        public let id: Int
        /// The label at the leading edge ("Certificate").
        public let label: String
        /// The value at the trailing edge ("Sectigo").
        public let value: String
    }

    /// The mark.
    public let mark: Mark
    /// The popover's heading in sentence case ("Signature not valid"), also
    /// the mark's accessibility label; the popover shows it in capitals.
    public let title: String
    /// The popover's text: the signer's address, or what is wrong.
    public let text: String
    /// The rows under the text; empty when something is wrong.
    public let rows: [Row]

    /// The popover's heading as drawn, in capitals.
    public var heading: String { title.uppercased() }

    /// Describe a signature.
    ///
    /// - Parameters:
    ///   - status: What the core found.
    ///   - day: Writes a date (Unix seconds) as a day; the system's
    ///     abbreviated date by default ("3 Mar 2027").
    public init(status: SigningStatus, day: (Int64) -> String = SigningNote.day) {
        switch status {
        case .smimeValid(let signer, let issuer, let validUntil):
            mark = .signed
            title = "Signed"
            text = signer
            rows = [
                Row(id: 0, label: "Certificate", value: issuer),
                Row(id: 1, label: "Valid until", value: day(validUntil)),
            ]
        case .pgpValid(let signer, let keyId, let keyFrom):
            mark = .signed
            title = "Signed"
            text = signer
            rows = [
                Row(id: 0, label: "PGP key", value: SigningNote.grouped(keyId)),
                Row(id: 1, label: "Key from", value: SigningNote.origin(keyFrom)),
            ]
        case .invalid:
            mark = .problem
            title = "Signature not valid"
            text = "This message was changed after it was signed."
            rows = []
        case .otherAddress(let signer, let from):
            mark = .problem
            title = "Signed by another address"
            text = "Signed by \(signer), not by \(from)."
            rows = []
        case .untrusted(let issuer):
            mark = .problem
            title = "Certificate not trusted"
            text = issuer.isEmpty ? "This Mac does not trust the issuer." : "This Mac does not trust the issuer, \(issuer)."
            rows = []
        case .expired(let expired):
            mark = .problem
            title = "Certificate expired"
            text = "The certificate expired on \(day(expired))."
            rows = []
        case .noKey(let from):
            mark = .unchecked
            title = "Signature not checked"
            text = "No key for \(from)."
            rows = []
        }
    }

    /// Write a date as a day, the way the system abbreviates dates.
    ///
    /// - Parameter unixSeconds: The date as Unix seconds.
    /// - Returns: The day, such as "3 Mar 2027".
    public static func day(_ unixSeconds: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(unixSeconds)).formatted(date: .abbreviated, time: .omitted)
    }

    /// Write a key id in groups of four, as people compare them.
    ///
    /// - Parameter keyID: The hex key id ("41C7D0B39E158F2A").
    /// - Returns: The id with a space after every fourth character ("41C7 D0B3 9E15 8F2A").
    public static func grouped(_ keyID: String) -> String {
        var groups: [String] = []
        var rest: Substring = Substring(keyID)
        while !rest.isEmpty {
            groups.append(String(rest.prefix(4)))
            rest = rest.dropFirst(4)
        }
        return groups.joined(separator: " ")
    }

    /// Where a key came from, in words.
    ///
    /// - Parameter origin: The key's origin.
    /// - Returns: The words for the "Key from" row.
    static func origin(_ origin: PgpKeyOrigin) -> String {
        switch origin {
        case .senderMail:
            return "This sender's mail"
        }
    }
}
