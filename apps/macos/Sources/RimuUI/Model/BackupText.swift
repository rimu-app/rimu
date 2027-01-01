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
    /// 3 signatures, 5 saved searches, 2 drafts, 1 unsent message.", without
    /// the kinds the file has none of; then, a line apart, what is missing
    /// from it: "Missing: 2 attachments." (Figma 680:98390).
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
            (counts.outbox, "unsent message", "unsent messages"),
        ]
        let parts: [String] = counted(kinds, locale: locale)
        let holds: String = parts.isEmpty ? "From \(date)." : "From \(date). \(parts.joined(separator: ", "))."
        let missing: [String] = lost(contents.without, locale: locale)
        return missing.isEmpty ? holds : "\(holds)\n\nMissing: \(missing.joined(separator: ", "))."
    }

    /// The numbers and what they count, without the kinds there are none of.
    ///
    /// - Parameters:
    ///   - kinds: Each number with the word for one and for any other number.
    ///   - locale: The locale to format the numbers in.
    /// - Returns: "2 drafts", "1 rule".
    private static func counted(_ kinds: [(count: UInt32, one: String, many: String)], locale: Locale) -> [String] {
        kinds.filter { $0.count > 0 }.map { counted($0.count, $0.one, $0.many, locale: locale) }
    }

    /// A number and what it counts.
    ///
    /// - Parameters:
    ///   - count: The number.
    ///   - one: The word for one.
    ///   - many: The word for any other number.
    ///   - locale: The locale to format the number in.
    /// - Returns: "2 drafts".
    private static func counted(_ count: UInt32, _ one: String, _ many: String, locale: Locale) -> String {
        "\(ActivityFormat.count(UInt64(count), locale: locale)) \(count == 1 ? one : many)"
    }

    /// What is lost with the files that are missing: whole unsent messages,
    /// and attachments, those of drafts and of templates together.
    ///
    /// - Parameters:
    ///   - losses: The numbers.
    ///   - locale: The locale to format them in.
    /// - Returns: "1 unsent message", "2 attachments"; without what nothing is lost of.
    private static func lost(_ losses: BackupLosses, locale: Locale) -> [String] {
        counted(
            [
                (losses.outgoingMessages, "unsent message", "unsent messages"),
                (losses.draftAttachments + losses.templateFiles, "attachment", "attachments"),
            ], locale: locale)
    }

    /// The banner after an export that left files out: "Backup saved without
    /// 2 files" / "Larger than 100 MB: site-plan.mov, tour.mov" (Figma
    /// 680:98402), the files of every reason after it. An unsent message is
    /// named by its subject. Files of one name are told apart by what they
    /// belong to: "terms.pdf (Offer), terms.pdf (Welcome)".
    ///
    /// - Parameters:
    ///   - contents: What the file holds, and the files it does not hold.
    ///   - locale: The locale to format the number in.
    /// - Returns: The banner; `nil` for a complete backup.
    static func exportBanner(for contents: BackupContents, locale: Locale = .current) -> BannerContent? {
        let files: [OmittedFile] = contents.omittedFiles
        guard !files.isEmpty else {
            return nil
        }
        let counts: [String: Int] = Dictionary(files.map { ($0.name, 1) }, uniquingKeysWith: +)
        let reasons: [OmissionReason] = [.tooLarge, .overTotal, .overCount, .unreadable]
        let details: [String] = reasons.compactMap { reason in
            let names: [String] = files.filter { $0.reason == reason }.map { file in
                let isShared: Bool = (counts[file.name] ?? 0) > 1
                let name: String = file.name.isEmpty ? "(no subject)" : file.name
                return isShared && !file.owner.isEmpty ? "\(name) (\(file.owner))" : name
            }
            return names.isEmpty ? nil : "\(words(for: reason)): \(names.joined(separator: ", "))"
        }
        return BannerContent(
            kind: .info, title: "Backup saved without \(counted(UInt32(files.count), "file", "files", locale: locale))",
            detail: details.joined(separator: ". "), action: "")
    }

    /// Why files are not in a backup, before their names.
    ///
    /// - Parameter reason: The reason.
    /// - Returns: "Larger than 100 MB".
    private static func words(for reason: OmissionReason) -> String {
        switch reason {
        case .tooLarge:
            return "Larger than 100 MB"
        case .overTotal:
            return "Over 1 GB together"
        case .overCount:
            return "Over 10,000 files"
        case .unreadable:
            return "Missing"
        }
    }

    /// The banner after an import or a recovery that could not put every
    /// unsent message or attachment back: "1 unsent message could not be
    /// restored" / "Its file is missing from the backup." (Figma 680:98412).
    /// Accounts that a recovery could not name come first, and the detail is
    /// what to do about them: "1 account could not be restored" / "Add it
    /// again. 3 rules and 2 snoozes are lost." (Figma 703:99806).
    ///
    /// - Parameters:
    ///   - losses: What was not put back.
    ///   - accounts: The accounts that were not put back, and what was theirs.
    ///   - hasBackup: Whether there was a backup to look in; without one the
    ///     detail does not speak of it.
    ///   - locale: The locale to format the numbers in.
    /// - Returns: The banner; `nil` when nothing is lost.
    static func lossBanner(
        for losses: BackupLosses, accounts: UnknownAccounts = UnknownAccounts(), hasBackup: Bool = true,
        locale: Locale = .current
    ) -> BannerContent? {
        let files: [String] = lost(losses, locale: locale)
        let what: [String] = counted([(accounts.accounts, "account", "accounts")], locale: locale) + files
        guard !what.isEmpty else {
            return nil
        }
        let detail: String
        if accounts.accounts > 0 {
            detail = addAgain(accounts, isOnlyLoss: files.isEmpty, locale: locale)
        } else {
            let count: UInt32 = losses.outgoingMessages + losses.draftAttachments + losses.templateFiles
            let missing: String = count == 1 ? "Its file is missing" : "Their files are missing"
            detail = hasBackup ? "\(missing) from the backup." : "\(missing)."
        }
        return BannerContent(kind: .info, title: "\(list(what)) could not be restored", detail: detail, action: "")
    }

    /// What to do about accounts that could not be put back, and what has to
    /// be made again: "Add it again. 3 rules and 2 snoozes are lost."
    ///
    /// - Parameters:
    ///   - accounts: The accounts and what was theirs.
    ///   - isOnlyLoss: Whether the title names nothing else, so that "it" is clear.
    ///   - locale: The locale to format the numbers in.
    /// - Returns: The text.
    private static func addAgain(_ accounts: UnknownAccounts, isOnlyLoss: Bool, locale: Locale) -> String {
        let isOne: Bool = accounts.accounts == 1
        let which: String = isOnlyLoss ? (isOne ? "it" : "them") : (isOne ? "the account" : "the accounts")
        let gone: [String] = counted(
            [
                (accounts.rules, "rule", "rules"), (accounts.snoozes, "snooze", "snoozes"),
                (accounts.signatures, "signature", "signatures"),
                (accounts.aliases, "sender address", "sender addresses"),
            ], locale: locale)
        guard !gone.isEmpty else {
            return "Add \(which) again."
        }
        let total: UInt32 = accounts.rules + accounts.snoozes + accounts.signatures + accounts.aliases
        let verb: String = total == 1 ? "is" : "are"
        return "Add \(which) again. \(list(gone)) \(verb) lost."
    }

    /// Join parts of a sentence: "a", "a and b", "a, b and c".
    ///
    /// - Parameter parts: The parts, at least one.
    /// - Returns: The text.
    private static func list(_ parts: [String]) -> String {
        guard let last = parts.last, parts.count > 1 else {
            return parts.first ?? ""
        }
        return "\(parts.dropLast().joined(separator: ", ")) and \(last)"
    }

    /// What the save panel of an export says about the file.
    static let exportNote: String = "Not encrypted. Includes drafts and unsent mail, but no passwords or downloaded mail."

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
