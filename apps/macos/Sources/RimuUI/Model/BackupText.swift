import Foundation
import RimuCore

/// The wording of backup, import and recovery.
enum BackupText {
    /// The General pane's line: "Last backup today at 09:12", or "No backup yet".
    ///
    /// - Parameters:
    ///   - date: When the newest automatic backup was made, if there is one.
    ///   - locale: The locale to format the date in.
    /// - Returns: The line.
    static func lastBackup(_ date: Date?, locale: Locale = .current) -> String {
        date.map { "Last backup \(RelativeDateText.inSentence($0, locale: locale))" } ?? "No backup yet"
    }

    /// The import dialog's text: "From 12 Dec 2026. 12 rules, 8 templates,
    /// 3 signatures, 5 saved searches, 2 drafts.", without the kinds the
    /// file has none of.
    ///
    /// - Parameters:
    ///   - contents: What the file holds.
    ///   - locale: The locale to format the date and the numbers in.
    /// - Returns: The text.
    static func summary(of contents: BackupContents, locale: Locale = .current) -> String {
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        let date: String = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(contents.createdAt)))
        let counts: BackupCounts = contents.counts
        let kinds: [(count: UInt32, one: String, many: String)] = [
            (counts.rules, "rule", "rules"),
            (counts.templates, "template", "templates"),
            (counts.signatures, "signature", "signatures"),
            (counts.savedSearches, "saved search", "saved searches"),
            (counts.drafts, "draft", "drafts"),
        ]
        let parts: [String] = kinds.filter { $0.count > 0 }.map { kind in
            "\(ActivityFormat.count(UInt64(kind.count), locale: locale)) \(kind.count == 1 ? kind.one : kind.many)"
        }
        return parts.isEmpty ? "From \(date)." : "From \(date). \(parts.joined(separator: ", "))."
    }

    /// The name an export starts with: "Rimu backup 2026-12-25.rimubackup".
    ///
    /// - Parameters:
    ///   - date: The day of the export.
    ///   - timeZone: The time zone the day is counted in.
    /// - Returns: The file name.
    static func exportFileName(on date: Date, timeZone: TimeZone = .current) -> String {
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return "Rimu backup \(formatter.string(from: date)).\(fileExtension)"
    }

    /// The extension of backup files.
    static let fileExtension: String = "rimubackup"

    /// The banner over the list after messages came back into the Outbox:
    /// "3 unsent messages are in the Outbox" / "They may have been sent
    /// already." with "Show".
    ///
    /// - Parameter count: How many messages, at least 1.
    /// - Returns: The banner.
    static func heldBanner(count: Int) -> BannerContent {
        BannerContent(
            kind: .info,
            title: count == 1 ? "1 unsent message is in the Outbox" : "\(count) unsent messages are in the Outbox",
            detail: count == 1 ? "It may have been sent already." : "They may have been sent already.",
            action: "Show")
    }
}

extension BackupFailure {
    /// Why it did not happen, in a few words (a banner's detail).
    var reason: String {
        switch self {
        case .NotABackup:
            return "It isn't a Rimu backup."
        case .BackupTooNew:
            return "A newer Rimu made it."
        case .BackupDamaged:
            return "The file is damaged."
        case .TooLarge:
            return "The backup is too large."
        case .NothingToBackUp:
            return "There is nothing to back up."
        case .NotDamaged:
            return "The database is in order."
        case .DatabaseDamaged:
            return "The database is damaged. Restart Rimu."
        case .NewerVersion:
            return "The database is from a newer Rimu."
        case .NoPermission:
            return "Rimu has no permission."
        case .DiskFull:
            return "Not enough disk space."
        case .InUse:
            return "Another Rimu is running."
        case .Storage(let message):
            return message
        }
    }

    /// The reason of any error a backup call threw.
    ///
    /// - Parameter error: The error.
    /// - Returns: The reason of a `BackupFailure`, else the error's own text.
    static func reason(of error: Error) -> String {
        (error as? BackupFailure)?.reason ?? ErrorText.describe(error)
    }
}

extension OpenError {
    /// The core's detail message.
    var detail: String {
        switch self {
        case .Damaged(let message), .NewerVersion(let message), .NoPermission(let message), .DiskFull(let message),
            .InUse(let message), .Other(let message):
            return message
        }
    }
}
