import Foundation

/// What a `mailto:` link asks for (RFC 6068): the recipients, a subject and
/// a body. Only `to`, `cc`, `bcc`, `subject` and `body` are read; every
/// other header field a link names (`from`, `attach`, `in-reply-to`, …) is
/// ignored, so a link can never attach a file or set a header of its own.
public struct MailtoLink: Equatable, Sendable {
    /// The longest link that is read at all, in UTF-8 bytes.
    public static let maxLength: Int = 64 * 1024
    /// The most addresses kept per field.
    public static let maxAddresses: Int = 100

    /// The `To` addresses, in the link's order: those of its path, then those of `to=` fields.
    public var to: [String] = []
    /// The `Cc` addresses.
    public var cc: [String] = []
    /// The `Bcc` addresses.
    public var bcc: [String] = []
    /// The subject, on one line.
    public var subject: String = ""
    /// The body, with `\n` line ends.
    public var body: String = ""

    /// Create a link's content.
    ///
    /// - Parameters:
    ///   - to: The `To` addresses.
    ///   - cc: The `Cc` addresses.
    ///   - bcc: The `Bcc` addresses.
    ///   - subject: The subject.
    ///   - body: The body.
    public init(to: [String] = [], cc: [String] = [], bcc: [String] = [], subject: String = "", body: String = "") {
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
    }

    /// Read a `mailto:` link.
    ///
    /// - Parameter url: The link.
    /// - Returns: Its content, or `nil` when the URL is not a `mailto:` link
    ///   or is longer than `maxLength`.
    public static func parse(_ url: URL) -> MailtoLink? {
        parse(url.absoluteString)
    }

    /// Read a `mailto:` link from its text.
    ///
    /// The path and each `to`, `cc` and `bcc` value are lists of addresses
    /// separated by commas (a comma inside an address is written `%2C`, so
    /// the lists are split before decoding). Values are percent-decoded as
    /// UTF-8 (a value that is not valid UTF-8 is dropped; `+` stays a plus
    /// sign). Field names are matched without regard to case. The first
    /// `subject` and the first `body` count. Control characters are removed
    /// from addresses and the subject (a line break in the subject becomes a
    /// space), and the body keeps only tabs and line breaks, `\r\n` and `\r`
    /// becoming `\n`.
    ///
    /// - Parameter text: The link, e.g. `mailto:anna@example.com?subject=Hi`.
    /// - Returns: Its content (which may be empty: `mailto:` alone asks for a
    ///   new message), or `nil` when the text is not a `mailto:` link or is
    ///   longer than `maxLength`.
    public static func parse(_ text: String) -> MailtoLink? {
        let prefix: String = "mailto:"
        guard text.utf8.count <= maxLength, text.count >= prefix.count,
            text.prefix(prefix.count).lowercased() == prefix
        else {
            return nil
        }
        var rest: Substring = text.dropFirst(prefix.count)
        if let fragment = rest.firstIndex(of: "#") {
            rest = rest[..<fragment]
        }
        let parts: [Substring] = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var link: MailtoLink = MailtoLink(to: addresses(in: parts[0]))
        var hasSubject: Bool = false
        var hasBody: Bool = false
        let query: Substring = parts.count > 1 ? parts[1] : ""
        for field in query.split(separator: "&", omittingEmptySubsequences: true) {
            let pair: [Substring] = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, let name = decoded(pair[0])?.lowercased() else {
                continue
            }
            // Deliberate fallback: the set of header fields a link may name
            // is open-ended, and all but these five are ignored on purpose.
            switch name {
            case "to":
                link.to.append(contentsOf: addresses(in: pair[1]))
            case "cc":
                link.cc.append(contentsOf: addresses(in: pair[1]))
            case "bcc":
                link.bcc.append(contentsOf: addresses(in: pair[1]))
            case "subject":
                if !hasSubject, let value = decoded(pair[1]) {
                    hasSubject = true
                    link.subject = oneLine(value)
                }
            case "body":
                if !hasBody, let value = decoded(pair[1]) {
                    hasBody = true
                    link.body = bodyText(value)
                }
            default:
                break
            }
        }
        link.to = Array(link.to.prefix(maxAddresses))
        link.cc = Array(link.cc.prefix(maxAddresses))
        link.bcc = Array(link.bcc.prefix(maxAddresses))
        return link
    }

    /// The addresses of a comma-separated, percent-encoded list.
    ///
    /// - Parameter list: The list as it stands in the link.
    /// - Returns: The decoded addresses without control characters or
    ///   surrounding spaces; empty and undecodable ones are left out.
    private static func addresses(in list: Substring) -> [String] {
        list.split(separator: ",", omittingEmptySubsequences: true).compactMap { item in
            guard let value = decoded(item) else {
                return nil
            }
            let address: String = oneLine(value)
            return address.isEmpty ? nil : address
        }
    }

    /// Percent-decode a value as UTF-8.
    ///
    /// - Parameter value: The encoded value.
    /// - Returns: The text, or `nil` when an escape is malformed or the bytes are not UTF-8.
    private static func decoded(_ value: Substring) -> String? {
        String(value).removingPercentEncoding
    }

    /// Make a value safe for a header line.
    ///
    /// - Parameter value: The decoded value.
    /// - Returns: The value on one line: line breaks and tabs become spaces,
    ///   other control characters go, and the ends are trimmed.
    private static func oneLine(_ value: String) -> String {
        var scalars: String.UnicodeScalarView = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" || scalar == "\u{2028}" || scalar == "\u{2029}" {
                scalars.append(" ")
            } else if !isControl(scalar) {
                scalars.append(scalar)
            }
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    /// Make a value safe as body text.
    ///
    /// - Parameter value: The decoded value.
    /// - Returns: The value with `\n` line ends and no control characters but tabs and line breaks.
    private static func bodyText(_ value: String) -> String {
        let unified: String = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var scalars: String.UnicodeScalarView = String.UnicodeScalarView()
        for scalar in unified.unicodeScalars where scalar == "\n" || scalar == "\t" || !isControl(scalar) {
            scalars.append(scalar)
        }
        return String(scalars)
    }

    /// Whether a scalar is a control character (C0, DEL, C1) or one that
    /// reorders or hides text (the bidirectional controls and zero-width
    /// characters a link could use to disguise an address).
    ///
    /// - Parameter scalar: The scalar.
    /// - Returns: `true` when it must not reach a header line.
    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF:
            return true
        default:
            // Deliberate fallback: every other scalar is ordinary text.
            return false
        }
    }
}
