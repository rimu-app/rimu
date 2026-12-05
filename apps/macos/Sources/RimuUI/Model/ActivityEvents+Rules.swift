import Foundation
import RimuCore

/// The Activity lines of mail rules (Figma "Rules · states", 3).
extension ActivityEvents {
    /// The lines of one run of an account's rules (a sync's rules step, a
    /// live update, or "apply to mail already in the Inbox"): "Ran rule
    /// <name>" · "3 messages" for each rule that changed mail, and the error
    /// "Couldn't run rule <name>" · "Label <name> not found" for each rule
    /// skipped because its label or folder is missing. A rule that matched
    /// without changing anything logs nothing.
    ///
    /// - Parameters:
    ///   - runs: What each rule did, in running order.
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - now: The time to log.
    ///   - locale: The locale for the counts.
    /// - Returns: The entries, in running order.
    public static func ruleRuns(
        _ runs: [RuleRun], accountID: Int64, accountName: String, now: Date, locale: Locale = .current
    ) -> [ActivityEntry] {
        runs.compactMap { run -> ActivityEntry? in
            if let skipped = run.skipped {
                return ActivityEntry(
                    time: now, accountID: accountID, accountName: accountName, status: .error,
                    text: "Couldn't run rule \(run.name)", result: missingText(skipped), detail: nil)
            }
            guard run.acted > 0 else {
                return nil
            }
            return ActivityEntry(
                time: now, accountID: accountID, accountName: accountName, status: .done, text: "Ran rule \(run.name)",
                result: ActivityFormat.messages(UInt64(run.acted), locale: locale), detail: nil)
        }
    }

    /// What a skipped rule is missing: "Label Finance not found", "Folder
    /// Receipts not found"; without the name when the rule no longer knows it.
    ///
    /// - Parameter reason: Why the rule was skipped.
    /// - Returns: The text.
    static func missingText(_ reason: RuleSkipReason) -> String {
        switch reason {
        case .labelMissing(let name):
            return name.map { "Label \($0) not found" } ?? "Label not found"
        case .folderMissing(let name):
            return name.map { "Folder \($0) not found" } ?? "Folder not found"
        }
    }

    /// "Apply to mail already in the Inbox" failed as a whole: the error
    /// "Couldn't run rule <name>" with the core's message as its details.
    ///
    /// - Parameters:
    ///   - name: The rule's name.
    ///   - message: The core's message.
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - now: The time to log.
    /// - Returns: The entry.
    public static func ruleRunFailed(name: String, message: String, accountID: Int64, accountName: String, now: Date)
        -> ActivityEntry
    {
        ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .error, text: "Couldn't run rule \(name)",
            result: nil, detail: ActivityErrorDetail(host: nil, message: message, fixable: false))
    }
}
