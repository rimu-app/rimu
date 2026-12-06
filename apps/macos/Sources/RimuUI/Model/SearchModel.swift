import Foundation
import RimuCore

/// Where the download of the search model (the embedding model behind
/// search by meaning) stands, while there is something to show.
public enum SearchModelState: Equatable, Sendable {
    /// Downloading: bytes on disk and the model's size.
    case downloading(done: UInt64, total: UInt64)
    /// The last download failed; it is tried again later, or at once with "Retry".
    case failed

    /// The RUNNING card while downloading (no account); none after a failure.
    public var operation: ActivityOperation? {
        switch self {
        case .downloading(let done, let total):
            return ActivityOperation(accountID: nil, accountName: nil, task: .searchModel, done: done, total: total)
        case .failed:
            return nil
        }
    }
}

/// What the "Search by meaning" row in Settings › General shows.
public struct SearchByMeaningRowState: Equatable, Sendable {
    /// Whether the switch is on.
    public let isOn: Bool
    /// The download's state under the label, if any.
    public let state: SearchModelState?

    /// Create a row state.
    ///
    /// - Parameters:
    ///   - isOn: Whether the switch is on.
    ///   - state: The download's state, if any.
    public init(isOn: Bool, state: SearchModelState?) {
        self.isOn = isOn
        self.state = state
    }
}

/// How the part of a background round that looks after the search model ended.
public enum SearchModelRound: Equatable, Sendable {
    /// Search by meaning is on and the model is on disk: mail can be indexed.
    case ready
    /// Search by meaning is off (the user's choice, or not chosen yet).
    case off
    /// Another download is still winding down; look again shortly.
    case busy
    /// The download failed (logged once).
    case failed
}

/// The wording around the search model (Figma 392:45981, 392:46048, 392:46085).
public enum SearchModelText {
    /// The switch's label in Settings › General and the step's title.
    public static let title: String = "Search by meaning"
    /// The onboarding step's line under the title.
    public static let pitch: String = "Find mail by what it is about, not only by its words."
    /// The caption after a failed download.
    public static let failed: String = "Couldn't download the model"
    /// The link beside the failure caption.
    public static let retry: String = "Retry"

    /// "487 MB": a size in whole decimal megabytes, as the design counts the download.
    ///
    /// - Parameter bytes: The size.
    /// - Returns: The text.
    public static func megabytes(_ bytes: UInt64) -> String {
        "\(bytes / 1_000_000) MB"
    }

    /// "198 MB of 487 MB".
    ///
    /// - Parameters:
    ///   - done: Bytes on disk.
    ///   - total: The model's size.
    /// - Returns: The counts.
    public static func counts(done: UInt64, total: UInt64) -> String {
        "\(megabytes(min(done, total))) of \(megabytes(total))"
    }

    /// The onboarding step's note: "Runs on this Mac. Downloads a 487 MB model in the background."
    ///
    /// - Parameter total: The model's size.
    /// - Returns: The note.
    public static func note(total: UInt64) -> String {
        "Runs on this Mac. Downloads a \(megabytes(total)) model in the background."
    }

    /// The caption under the switch: the download's progress, the failure, or none.
    ///
    /// - Parameter state: Where the download stands, if anywhere.
    /// - Returns: The caption, or `nil` for no caption.
    public static func caption(_ state: SearchModelState?) -> String? {
        switch state {
        case .downloading(let done, let total):
            return "Downloading model · \(counts(done: done, total: total))"
        case .failed:
            return failed
        case nil:
            return nil
        }
    }
}

extension ActivityEvents {
    /// "Downloaded the search model" · "487 MB". No account.
    ///
    /// - Parameters:
    ///   - bytes: The model's size.
    ///   - now: The time to log.
    /// - Returns: The entry.
    public static func searchModelDownloaded(bytes: UInt64, now: Date) -> ActivityEntry {
        ActivityEntry(
            time: now, accountID: nil, accountName: nil, status: .done, text: "Downloaded the search model",
            result: SearchModelText.megabytes(bytes), detail: nil)
    }

    /// "Couldn't download the search model" with the reason as details. No account.
    ///
    /// - Parameters:
    ///   - reason: The core's message.
    ///   - now: The time to log.
    /// - Returns: The entry.
    public static func searchModelFailed(reason: String, now: Date) -> ActivityEntry {
        ActivityEntry(
            time: now, accountID: nil, accountName: nil, status: .error, text: "Couldn't download the search model",
            result: nil, detail: ActivityErrorDetail(host: nil, message: reason, fixable: false))
    }
}
