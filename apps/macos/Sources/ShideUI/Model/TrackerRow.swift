import ShideCore

/// A row of the trackers popover (Figma 201:24144): the vendor with its host
/// beside it, or for a tracker that is not on the list the host alone.
public struct TrackerRow: Equatable, Identifiable, Sendable {
    /// The row's position in the popover.
    public let id: Int
    /// The leading text: the vendor, or the host for an unnamed tracker.
    public let title: String
    /// The host shown at the trailing edge; `nil` for an unnamed tracker.
    public let host: String?

    /// The popover's rows for a rendering's blocked trackers, in their order.
    ///
    /// - Parameter trackers: The distinct (vendor, host) pairs the core removed.
    /// - Returns: One row per pair.
    public static func rows(of trackers: [BlockedTracker]) -> [TrackerRow] {
        trackers.enumerated().map { index, tracker in
            if let vendor = tracker.vendor, !vendor.isEmpty {
                return TrackerRow(id: index, title: vendor, host: tracker.host)
            }
            return TrackerRow(id: index, title: tracker.host, host: nil)
        }
    }
}
