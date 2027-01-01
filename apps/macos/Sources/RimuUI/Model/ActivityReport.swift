import Foundation

/// The Activity log for a bug report (Figma "Activity: Copy for a Bug
/// Report"): what the window shows, without anything that names a person, a
/// server, a folder, a label or a rule.
///
/// Nothing is taken from the log word for word. A line is made of phrases
/// known here and of numbers; whatever they do not cover becomes a general
/// phrase, so a new kind of entry leaves words out rather than letting them
/// through.
public enum ActivityReport {
    /// The most lines in a report: running work first, then the newest entries.
    public static let limit: Int = 100

    /// The report's text: running work, then the entries, newest first, as
    /// "14:02 Sync failed · Account 1 · timed out".
    ///
    /// - Parameters:
    ///   - operations: The running work the window shows.
    ///   - entries: The entries the window shows, newest first.
    ///   - accountIDs: The accounts in the sidebar's order, which numbers them.
    ///   - now: The current time; entries of other days carry their date.
    ///   - calendar: The calendar and time zone for the times.
    ///   - locale: The locale for the counts.
    /// - Returns: The lines, or the empty string when nothing is shown.
    public static func text(
        operations: [ActivityOperation], entries: [ActivityEntry], accountIDs: [Int64], now: Date = Date(),
        calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        var numbers: AccountNumbers = AccountNumbers(accountIDs: accountIDs)
        var lines: [String] = operations.prefix(limit).map { operation in
            let parts: [String?] = [
                "Running: \(operation.task.title)", numbers.title(id: operation.accountID, name: operation.accountName),
                operation.counts(locale: locale),
            ]
            return parts.compactMap { $0 }.joined(separator: " · ")
        }
        for entry in entries.prefix(limit - lines.count) {
            let parts: [String?] = [
                "\(time(entry.time, now: now, calendar: calendar)) \(what(entry.text))",
                numbers.title(id: entry.accountID, name: entry.accountName), outcome(entry),
            ]
            lines.append(parts.compactMap { $0 }.joined(separator: " · "))
        }
        return lines.joined(separator: "\n")
    }

    /// "14:02", with the date in front for a day other than today.
    ///
    /// - Parameters:
    ///   - date: The entry's time.
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The text.
    private static func time(_ date: Date, now: Date, calendar: Calendar) -> String {
        let format: Date.FormatString =
            calendar.isDate(date, inSameDayAs: now)
            ? "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
            : """
            \(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \
            \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)
            """
        return date.formatted(Date.VerbatimFormatStyle(format: format, timeZone: calendar.timeZone, calendar: calendar))
    }

    // MARK: What happened

    /// A count as the log writes it: digits with any grouping.
    private static let number: String = #"\p{Nd}[\p{Nd}.,'’\s]*"#

    /// The wordings an entry can have, each matched from its start to its
    /// end, and what the report says for it (`$1` is the first group).
    private static let wordings: [(pattern: String, says: String)] = [
        (
            "(Synced|Signed in|New mail in Inbox|Sign-in failed|Offline, will retry|Couldn't send|Archived|Deleted|Marked read"
                + "|Marked unread|Starred|Unstarred|Moved to (?:Trash|Spam|Inbox)|Updated the tracker list"
                + "|Couldn't update the tracker list|Search by meaning is ready|Couldn't prepare search by meaning"
                + "|Downloaded the search model|Couldn't download the search model"
                + "|Couldn't delete the sign-in from the Keychain)", "$1"
        ),
        ("((?:Sent|Couldn't send|Indexed) \(number)messages?)", "$1"),
        ("(Couldn't save \(number)sent messages? to Sent)", "$1"),
        ("((?:Archived|Deleted) \(number)(?:messages?|conversations?))", "$1"),
        ("(Moved \(number)(?:messages?|conversations?) to (?:Trash|Spam|Inbox))", "$1"),
        ("(Marked \(number)as (?:read|unread)|(?:Starred|Unstarred) \(number))", "$1"),
        ("(Moved \(number)(?:messages?|conversations?)) to .*", "$1 to a folder"),
        ("Moved to .*", "Moved to a folder"),
        ("(Left (?:a copy|\(number)copies)) in .*", "$1 in a folder"),
        ("Added .* to (\(number)(?:messages?|conversations?))", "Added a label to $1"),
        ("Added .*", "Added a label"),
        ("Removed .* from (\(number)(?:messages?|conversations?))", "Removed a label from $1"),
        ("Removed .*", "Removed a label"),
        ("Synced .*", "Synced"),
        ("Couldn't reach .*", "Couldn't reach the server"),
        ("No saved sign-in for .*", "No saved sign-in"),
        ("Sync failed: .*", "Sync failed"),
        ("Ran rule .*", "Ran a rule"),
        ("Couldn't run rule .*", "Couldn't run a rule"),
    ] + lostUndos

    /// The wordings of an Undo that was given up, as `wordings`. Their
    /// details are subjects, not a reason.
    private static let lostUndos: [(pattern: String, says: String)] = [
        ("(Couldn't move \(number)messages? back to) .*", "$1 a folder"),
        ("Couldn't remove label .* from (\(number)messages?)", "Couldn't remove a label from $1"),
        ("Couldn't add label .* back to (\(number)messages?)", "Couldn't add a label back to $1"),
    ]

    /// Whether an entry is about an Undo that was given up, so that its
    /// details are subjects.
    ///
    /// - Parameter entry: The entry.
    /// - Returns: `true` for one of `ActivityEvents.lostUndo`.
    static func isLostUndo(_ entry: ActivityEntry) -> Bool {
        entry.status == .error
            && lostUndos.contains { rewrite(entry.text, matching: $0.pattern, as: $0.says) != nil }
    }

    /// What an entry says, in known words only.
    ///
    /// - Parameter text: The entry's text.
    /// - Returns: The phrase; "Other event" for a wording that is not known.
    static func what(_ text: String) -> String {
        for wording in wordings {
            if let phrase = rewrite(text, matching: wording.pattern, as: wording.says) {
                return phrase
            }
        }
        return "Other event"
    }

    // MARK: How it ended

    /// The end of an entry's line: the reason of an error, else its result.
    ///
    /// - Parameter entry: The entry.
    /// - Returns: The text, or `nil` when there is nothing to add.
    private static func outcome(_ entry: ActivityEntry) -> String? {
        switch entry.status {
        case .error:
            if isLostUndo(entry) {
                return nil
            }
            if let detail = entry.detail {
                return reason(detail.message, isSending: entry.text.hasPrefix("Couldn't send"))
            }
            if entry.text.hasPrefix("Sync failed: ") {
                return reason(entry.text, isSending: false)
            }
            return entry.result.flatMap(result)
        case .done, .running:
            return entry.result.flatMap(result)
        }
    }

    /// The results an entry can have, as `wordings`.
    private static let results: [(pattern: String, says: String)] = [
        ("(\(number)(?:new|messages?|trackers|s|kB|KB|MB|GB)(?: · \(number)s)?)", "$1"),
        ("(Label|Folder)(?: .*)? not found", "$1 not found"),
    ]

    /// An entry's result, in known words only.
    ///
    /// - Parameter text: The result.
    /// - Returns: The phrase, or `nil` for one that is not known.
    static func result(_ text: String) -> String? {
        results.lazy.compactMap { rewrite(text, matching: $0.pattern, as: $0.says) }.first
    }

    /// What a server's or the system's message comes down to: words in it
    /// (in lower case), and the phrase for them. The first that fits is used.
    private static let reasons: [(words: [String], says: String)] = [
        (["may have been delivered"], "may have been delivered"),
        (["timed out", "timeout"], "timed out"),
        (["connection refused"], "connection refused"),
        (["certificate", "tls error", "ssl"], "no secure connection"),
        (["lookup", "nodename", "not resolve", "no such host"], "server not found"),
        (
            ["login failed", "authenticationfailed", "invalid credentials", "invalid_grant", "invalid_client"],
            "sign-in refused"
        ),
        (["connection reset", "connection closed", "broken pipe", "eof"], "connection lost"),
        (["no space left", "disk full", "disk is full"], "disk full"),
        (["database", "i/o error"], "storage error"),
        (["network error", "unreachable", "offline"], "network error"),
        (["imap error"], "IMAP error"),
        (["smtp error"], "SMTP error"),
    ]

    /// An SMTP server's refusal as the core writes it, "Code: 550, …" or
    /// "550 5.1.1 …", with its three digits as the first group. Any other
    /// number is none: a port, a count, or the seconds of "timed out after 450 seconds".
    private static let smtpReply: String =
        #"(?s)(?:SMTP error: )?(?:Unexpected reply: |Authentication failed: )?"#
        + #"(?:Code: )?([45]\d\d)(?![\w.:])(?!\s+(?:ms|s|sec|seconds?|min|minutes?|messages?|bytes|[kKMG]B)\b).*"#

    /// Why something failed: one of the known phrases, with the server's
    /// three digits for a refused message or a web request.
    ///
    /// - Parameters:
    ///   - message: The message of the server or the system.
    ///   - isSending: Whether it is about mail that could not be sent, whose
    ///     message can be the server's reply.
    /// - Returns: The phrase; "other error" when nothing fits.
    static func reason(_ message: String, isSending: Bool) -> String {
        if let status = rewrite(message, matching: #"(?s).*?\bHTTP (\d{3})\b.*"#, as: "HTTP $1") {
            return status
        }
        if isSending, let code = rewrite(message, matching: smtpReply, as: "refused ($1)") {
            return code
        }
        let lower: String = message.lowercased()
        return reasons.first { $0.words.contains { lower.contains($0) } }?.says ?? "other error"
    }

    /// Match a whole text and say it in other words.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - pattern: The regular expression it has to match from start to end.
    ///   - says: The template of the result (`$1` is the first group).
    /// - Returns: The result, or `nil` without a match.
    private static func rewrite(_ text: String, matching pattern: String, as says: String) -> String? {
        let whole: String = "^(?:\(pattern))$"
        guard text.range(of: whole, options: .regularExpression) != nil else {
            return nil
        }
        return text.replacingOccurrences(of: whole, with: says, options: .regularExpression)
    }
}

/// Numbers accounts for a report: those in the sidebar by their place, then
/// any others (removed since) as they come up.
private struct AccountNumbers {
    /// What tells accounts apart: the id, or the name of one that has none any more.
    private enum Key: Hashable {
        /// An account's id.
        case id(Int64)
        /// The name a removed account had.
        case name(String)
    }

    /// The numbers given so far.
    private var numbers: [Key: Int] = [:]

    /// Number the sidebar's accounts.
    ///
    /// - Parameter accountIDs: The accounts, in order.
    init(accountIDs: [Int64]) {
        for id in accountIDs where numbers[.id(id)] == nil {
            numbers[.id(id)] = numbers.count + 1
        }
    }

    /// "Account 1".
    ///
    /// - Parameters:
    ///   - id: The account's id, if any.
    ///   - name: Its name, if any.
    /// - Returns: The text, or `nil` for work that belongs to no account.
    mutating func title(id: Int64?, name: String?) -> String? {
        guard let key: Key = id.map(Key.id) ?? name.map(Key.name) else {
            return nil
        }
        let number: Int = numbers[key] ?? numbers.count + 1
        numbers[key] = number
        return "Account \(number)"
    }
}
