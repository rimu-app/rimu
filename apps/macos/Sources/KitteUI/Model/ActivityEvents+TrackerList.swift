import Foundation
import KitteCore

extension ActivityEvents {
    /// The entry for a tracker list refresh, in the design's wording, or
    /// `nil` when it changed nothing worth logging. A new list logs "Updated
    /// the tracker list" with its vendor count and the check's duration; a
    /// failure logs "Couldn't update the tracker list" with the reason as
    /// details. Unchanged, not due and not configured log nothing. The entry
    /// belongs to no account.
    ///
    /// - Parameters:
    ///   - outcome: What the core's refresh returned.
    ///   - duration: How long the refresh took.
    ///   - now: The time to log.
    ///   - locale: The locale for the count.
    /// - Returns: The entry, or `nil`.
    public static func trackerList(
        outcome: TrackerListRefresh, duration: Duration, now: Date, locale: Locale = .current
    ) -> ActivityEntry? {
        switch outcome {
        case .updated(let vendors, _, _):
            let count: String = ActivityFormat.count(UInt64(vendors), locale: locale)
            return ActivityEntry(
                time: now, accountID: nil, accountName: nil, status: .done, text: "Updated the tracker list",
                result: "\(count) trackers · \(ActivityFormat.duration(duration))", detail: nil)
        case .failed(let reason):
            return ActivityEntry(
                time: now, accountID: nil, accountName: nil, status: .error, text: "Couldn't update the tracker list",
                result: nil, detail: ActivityErrorDetail(host: nil, message: reason, fixable: false))
        case .unchanged, .notDue, .notConfigured:
            return nil
        }
    }
}
