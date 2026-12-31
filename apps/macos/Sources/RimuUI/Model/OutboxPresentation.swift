import Foundation
import RimuCore

/// Where a waiting message stands, for its row and its reading pane.
public enum OutboxPhase: Equatable, Sendable {
    /// A delivery pass for its account is running and it is due.
    case sending
    /// Waiting for its first attempt (also inside the undo-send delay).
    case queued
    /// Held until a time the user chose ("Send Later"), Unix seconds.
    case scheduled(until: Int64)
    /// Offline: it goes out when the connection returns.
    case waiting(attempts: UInt32)
    /// The last attempt failed: refused for good, or failed and waiting for a retry.
    case failed(short: String, plain: String, attempts: UInt32)
    /// It was to be signed and could not be, so nothing was sent; the
    /// reason is the core's ("S/MIME certificate expired").
    case unsigned(reason: String)
    /// It was to be encrypted and could not be, so nothing was sent; the
    /// reason is the core's ("Tomás Ruiz’s key has expired").
    case unencrypted(reason: String)
}

/// The colour of a row's status line.
public enum OutboxTone: Equatable, Sendable {
    /// text/accent ("Sending…").
    case accent
    /// text/secondary ("Waiting to send").
    case secondary
    /// status/warning ("Waiting for connection · …").
    case warning
    /// status/danger ("Not sent · …").
    case danger
}

/// The colour set of the "Send status" strip.
public enum SendStatusKind: Equatable, Sendable {
    /// status/danger-soft, icon/alert, status/danger text.
    case failed
    /// status/warning-soft, icon/cloud-off, status/warning text.
    case offline
    /// bg/window, icon/clock, text/secondary text ("Queued" or "Sending…").
    case pending
    /// Held until a chosen time: a clock, neutral.
    case scheduled
}

/// A text link of the strip.
public enum SendStatusLink: Equatable, Sendable {
    /// Try again now.
    case retry
    /// Send a scheduled message at once.
    case sendNow
    /// Take it back into compose.
    case edit
    /// Take it back to Drafts.
    case cancel

    /// The link's text.
    public var title: String {
        switch self {
        case .retry:
            return "Retry"
        case .sendNow:
            return "Send Now"
        case .edit:
            return "Edit"
        case .cancel:
            return "Cancel"
        }
    }
}

/// What the strip shows.
public struct SendStatusStripState: Equatable, Sendable {
    /// Its colours and icon.
    public let kind: SendStatusKind
    /// The text.
    public let text: String
    /// The links, in order.
    public let links: [SendStatusLink]
}

/// The Outbox's wording (Figma "13 · Outbox"), as pure functions over the
/// core's entries and the stored error texts.
///
/// Error texts come in a few shapes: an SMTP reply ("Code: 550, Enhanced
/// code: 5.1.1, Message: Mailbox unavailable"), a refused sign-in ("login
/// failed: …"), or a broken connection ("network error: …", "TLS error: …",
/// "timed out after …", "SMTP error: …"), or a message that could not be
/// signed ("Could not sign: S/MIME certificate expired").
public enum OutboxPresentation {
    /// The phase of a message.
    ///
    /// A message refused for good stays failed. One the core is handing to
    /// the SMTP server is being sent. Offline, the rest wait for the
    /// connection. A due message whose account has a pass running is being
    /// sent. A queued message whose last attempt failed is retried at
    /// the next pass but reads as failed, as the frame shows it; one never
    /// tried is queued.
    ///
    /// - Parameters:
    ///   - entry: The entry.
    ///   - now: The current time (Unix seconds).
    ///   - offline: Whether the app is offline.
    ///   - passRunning: Whether a delivery pass of its account is running.
    ///   - host: The account's SMTP host, if known (for "couldn't reach …").
    /// - Returns: The phase.
    public static func phase(_ entry: OutboxEntry, now: Int64, offline: Bool, passRunning: Bool, host: String?) -> OutboxPhase {
        let failure: OutboxPhase? = entry.error.map { error in
            if let reason = couldNotSignReason(error) {
                return .unsigned(reason: reason)
            }
            if let reason = couldNotEncryptReason(error) {
                return .unencrypted(reason: reason)
            }
            return .failed(
                short: shortReason(error, host: host), plain: plainReason(error, host: host), attempts: entry.attempts)
        }
        switch entry.status {
        case .failed:
            return failure ?? .failed(short: "", plain: "", attempts: entry.attempts)
        case .sending:
            return .sending
        case .queued, .sent:
            // A message the user scheduled says when it goes, whatever the connection.
            if entry.scheduled && entry.notBefore > now {
                return .scheduled(until: entry.notBefore)
            }
            if offline {
                return .waiting(attempts: entry.attempts)
            }
            if passRunning && entry.notBefore <= now {
                return .sending
            }
            if entry.attempts > 0, let failure {
                return failure
            }
            return .queued
        }
    }

    /// "tried 3 times" ("tried 1 time" for one).
    ///
    /// - Parameter attempts: Failed attempts.
    /// - Returns: The text.
    public static func tried(_ attempts: UInt32) -> String {
        attempts == 1 ? "tried 1 time" : "tried \(attempts) times"
    }

    /// A row's status line.
    ///
    /// - Parameter phase: The phase.
    /// - Returns: The text.
    public static func snippet(_ phase: OutboxPhase) -> String {
        switch phase {
        case .sending:
            return "Sending…"
        case .queued:
            return "Waiting to send"
        case .scheduled(let until):
            return "Sends \(LaterTimes.label(Date(timeIntervalSince1970: TimeInterval(until))))"
        case .waiting(let attempts):
            return attempts == 0 ? "Waiting for connection" : "Waiting for connection · \(tried(attempts))"
        case .failed(let short, _, let attempts):
            return "Not sent · \(short) · \(tried(attempts))"
        case .unsigned:
            // Figma 626:88311: the row does not count tries; the strip has the reason.
            return "Not sent · could not sign"
        case .unencrypted:
            return "Not sent · could not encrypt"
        }
    }

    /// A row's status colour.
    ///
    /// - Parameter phase: The phase.
    /// - Returns: The tone.
    public static func tone(_ phase: OutboxPhase) -> OutboxTone {
        switch phase {
        case .sending:
            return .accent
        case .queued, .scheduled:
            return .secondary
        case .waiting:
            return .warning
        case .failed, .unsigned, .unencrypted:
            return .danger
        }
    }

    /// The strip under the subject in the reading pane.
    ///
    /// - Parameter phase: The phase.
    /// - Returns: Its colours, text and links (only Cancel while sending).
    public static func strip(_ phase: OutboxPhase) -> SendStatusStripState {
        let all: [SendStatusLink] = [.retry, .edit, .cancel]
        switch phase {
        case .sending:
            return SendStatusStripState(kind: .pending, text: "Sending…", links: [.cancel])
        case .queued:
            return SendStatusStripState(kind: .pending, text: "Queued", links: all)
        case .scheduled(let until):
            // Figma 496:60245: when it goes, and that Rimu has to be open for it.
            return SendStatusStripState(
                kind: .scheduled,
                text: "Sends \(LaterTimes.full(Date(timeIntervalSince1970: TimeInterval(until)))), only while Rimu is open",
                links: [.sendNow, .edit, .cancel])
        case .waiting:
            return SendStatusStripState(
                kind: .offline, text: "Waiting for connection · sends when you are back online", links: all)
        case .failed(_, let plain, _):
            return SendStatusStripState(kind: .failed, text: plain.isEmpty ? "Not sent" : "Not sent · \(plain)", links: all)
        case .unsigned(let reason), .unencrypted(let reason):
            return SendStatusStripState(kind: .failed, text: reason.isEmpty ? "Not sent" : "Not sent · \(reason)", links: all)
        }
    }

    /// The row's sender line: "To: <first recipient>", plus " +N" for the others.
    ///
    /// - Parameters:
    ///   - recipients: Every recipient address (To, Cc, Bcc).
    ///   - people: The To recipients with names, once loaded.
    /// - Returns: The line.
    public static func senderLine(recipients: [String], people: [Person]?) -> String {
        guard let first = recipients.first else {
            return "To:"
        }
        let named: Person? = people?.first { SenderAddresses.same($0.email, first) } ?? people?.first
        let name: String = named.flatMap { person in
            person.name.flatMap { $0.isEmpty ? nil : $0 }
        } ?? first
        let more: Int = recipients.count - 1
        return more > 0 ? "To: \(name) +\(more)" : "To: \(name)"
    }

    /// The recipients for the meta line: names where known, else addresses.
    ///
    /// - Parameters:
    ///   - people: To and Cc recipients.
    ///   - bcc: Bcc addresses.
    /// - Returns: The list, comma-separated.
    public static func recipientList(people: [Person], bcc: [String]) -> String {
        (people.map { person in person.name.flatMap { $0.isEmpty ? nil : $0 } ?? person.email } + bcc)
            .joined(separator: ", ")
    }

    /// The meta line: "To <recipients> · from <account> · tried N times ·
    /// last try HH:MM" (the last two parts only after an attempt).
    ///
    /// - Parameters:
    ///   - recipients: The recipients as text.
    ///   - account: The account's name.
    ///   - attempts: Failed attempts; 0 for a message that could not be
    ///     signed, which was never handed to the server.
    ///   - lastAttempt: When the last one failed (Unix seconds).
    ///   - calendar: The calendar and time zone.
    /// - Returns: The line.
    public static func metaLine(
        recipients: String, account: String, attempts: UInt32, lastAttempt: Int64?, calendar: Calendar = .current
    ) -> String {
        var parts: [String] = ["To \(recipients)", "from \(account)"]
        if attempts > 0 {
            parts.append(tried(attempts))
            if let lastAttempt {
                parts.append("last try \(clock(lastAttempt, calendar: calendar))")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// "10:02": hours and minutes, 24-hour.
    ///
    /// - Parameters:
    ///   - seconds: Unix seconds.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The time.
    static func clock(_ seconds: Int64, calendar: Calendar) -> String {
        let parts: DateComponents = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(seconds)))
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// The status line: "Offline · N waiting to send" while offline with
    /// mail waiting; otherwise the sync status as it is.
    ///
    /// - Parameters:
    ///   - status: The sync status.
    ///   - base: The line's text without the Outbox.
    ///   - waiting: Messages waiting to be sent.
    /// - Returns: The text.
    public static func statusLineText(status: SyncStatus, base: String, waiting: Int) -> String {
        guard waiting > 0, case .failed(let failure) = status else {
            return base
        }
        switch failure {
        case .offline:
            return "Offline · \(waiting) waiting to send"
        case .signIn, .missingSecret, .other:
            return base
        }
    }

    // MARK: Reasons

    /// What the core's error text starts with when a message could not be
    /// signed (`rimu_core::COULD_NOT_SIGN`).
    static let couldNotSignPrefix: String = "Could not sign:"

    /// Why a message was not signed, if that is why it was not sent.
    ///
    /// - Parameter error: The stored error text.
    /// - Returns: The core's reason ("S/MIME certificate expired"), or `nil` for any other error.
    public static func couldNotSignReason(_ error: String) -> String? {
        reason(after: couldNotSignPrefix, in: error)
    }

    /// What the core's error text starts with when a message could not be
    /// encrypted (`rimu_core::COULD_NOT_ENCRYPT`).
    static let couldNotEncryptPrefix: String = "Could not encrypt:"

    /// Why a message was not encrypted, if that is why it was not sent.
    ///
    /// - Parameter error: The stored error text.
    /// - Returns: The core's reason ("No key for Tomás Ruiz"), or `nil` for any other error.
    public static func couldNotEncryptReason(_ error: String) -> String? {
        reason(after: couldNotEncryptPrefix, in: error)
    }

    /// Whether a message was held back over keys or certificates: it was
    /// never tried, and a retry reads them again first.
    ///
    /// - Parameter error: The stored error text; `nil` for none.
    /// - Returns: Whether it could not be signed or encrypted.
    public static func lacksCredentials(_ error: String?) -> Bool {
        error.map { couldNotSignReason($0) != nil || couldNotEncryptReason($0) != nil } ?? false
    }

    /// The rest of an error text that starts with a prefix.
    ///
    /// - Parameters:
    ///   - prefix: The prefix.
    ///   - error: The stored error text.
    /// - Returns: What follows it, or `nil` for a text that starts otherwise.
    private static func reason(after prefix: String, in error: String) -> String? {
        let text: String = error.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(prefix) else {
            return nil
        }
        return text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
    }

    /// What kind of error a stored text is.
    private enum ErrorShape {
        /// An SMTP reply: its code and message.
        case reply(code: String, message: String)
        /// A refused sign-in.
        case signIn
        /// A broken connection.
        case connection
        /// Anything else, as stored.
        case other(String)
    }

    /// Classify a stored error text.
    ///
    /// - Parameter error: The text.
    /// - Returns: Its shape.
    private static func shape(_ error: String) -> ErrorShape {
        let text: String = error.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower: String = text.lowercased()
        if lower.hasPrefix("login failed") {
            return .signIn
        }
        if let code = match(#"Code: (\d{3})"#, in: text) {
            let message: String = match(#"Message: (.*)"#, in: text) ?? ""
            return .reply(code: code, message: message)
        }
        for prefix in ["network error", "tls error", "timed out", "smtp error"] where lower.hasPrefix(prefix) {
            return .connection
        }
        return .other(text)
    }

    /// The short reason in a row: "550 mailbox unavailable", "sign-in
    /// expired", "couldn't reach <host>", or the first sentence of the text.
    ///
    /// - Parameters:
    ///   - error: The stored error text.
    ///   - host: The account's SMTP host, if known.
    /// - Returns: The reason.
    public static func shortReason(_ error: String, host: String?) -> String {
        switch shape(error) {
        case .reply(let code, let message):
            let detail: String = sentence(message)
            return detail.isEmpty ? code : "\(code) \(lowerFirst(detail))"
        case .signIn:
            return "sign-in expired"
        case .connection:
            return "couldn't reach \(host ?? "the server")"
        case .other(let text):
            return sentence(text)
        }
    }

    /// The reason in plain words for the strip: "the server said the mailbox
    /// does not exist (550)", "sign-in expired", "couldn't reach <host>".
    ///
    /// - Parameters:
    ///   - error: The stored error text.
    ///   - host: The account's SMTP host, if known.
    /// - Returns: The reason.
    public static func plainReason(_ error: String, host: String?) -> String {
        switch shape(error) {
        case .reply(let code, let message):
            // The frame's wording for 550; other replies quote the server's own text.
            let words: String = code == "550" ? "the mailbox does not exist" : lowerFirst(sentence(message))
            return words.isEmpty ? "the server refused it (\(code))" : "the server said \(words) (\(code))"
        case .signIn, .connection, .other:
            return shortReason(error, host: host)
        }
    }

    /// The first sentence of a text, without a leading enhanced status code
    /// ("5.1.1 ") and without the final full stop.
    ///
    /// - Parameter text: The text.
    /// - Returns: The sentence.
    private static func sentence(_ text: String) -> String {
        var line: String = text.split(separator: "\n").first.map(String.init) ?? ""
        if let code = match(#"^(\d\.\d{1,3}\.\d{1,3}\s+)"#, in: line) {
            line = String(line.dropFirst(code.count))
        }
        if let end = line.range(of: ". ") {
            line = String(line[..<end.lowerBound])
        }
        if line.hasSuffix(".") {
            line.removeLast()
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// A text with its first letter lower-cased ("Mailbox unavailable" → "mailbox unavailable").
    ///
    /// - Parameter text: The text.
    /// - Returns: The text.
    private static func lowerFirst(_ text: String) -> String {
        guard let first = text.first else {
            return text
        }
        return first.lowercased() + text.dropFirst()
    }

    /// The first capture group of a pattern in a text.
    ///
    /// - Parameters:
    ///   - pattern: The regular expression.
    ///   - text: The text.
    /// - Returns: The captured text, if the pattern matched.
    private static func match(_ pattern: String, in text: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
            let result = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            result.numberOfRanges > 1, let range = Range(result.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[range])
    }
}
