import AppKit
import Foundation
import RimuCore

/// Development snapshots only: puts the tracker UI into the states of the
/// Figma "Trackers · states" board (201:24070), in memory, so each can be
/// photographed. Never used in normal runs.
///
/// - `RIMU_SNAPSHOT_WINDOW_SIZE=1440x900` sizes the main window's content
///   first (the "Newsletter, link hover" screen is 1440 x 900).
/// - `RIMU_SNAPSHOT_TRACKERS=1` opens the trackers popover of the first
///   expanded message whose note names trackers.
/// - `RIMU_SNAPSHOT_WHY=1` opens the (i) popover of the first expanded
///   message whose note has the (i) button (Figma "Remote content ·
///   unverified sender").
/// - `RIMU_SNAPSHOT_REMOTE_POPOVER=1` opens the remote content popover of
///   the first expanded message whose sender is always loaded (Figma "42 ·
///   Quieter remote content note").
/// - `RIMU_SNAPSHOT_LINK_HOVER=<url>` shows the link destination label for
///   that address, as if the pointer rested on such a link.
/// - `RIMU_SNAPSHOT_TRACKER_LIST=failed` marks the tracker list's last check
///   as failed (Settings › Remote content's danger caption).
@MainActor
enum TrackersSnapshotSample {
    /// Resize the main window's content when `RIMU_SNAPSHOT_WINDOW_SIZE` asks.
    ///
    /// - Parameter environment: The process environment.
    static func sizeWindow(environment: [String: String]) {
        guard let value = environment["RIMU_SNAPSHOT_WINDOW_SIZE"], let size = size(from: value),
            let window = NSApp.windows.first(where: { $0.isVisible })
        else {
            return
        }
        window.setContentSize(size)
    }

    /// A size written "<width>x<height>".
    ///
    /// - Parameter text: The text.
    /// - Returns: The size, or `nil` when it does not parse.
    static func size(from text: String) -> CGSize? {
        let parts: [Double] = text.lowercased().split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else {
            return nil
        }
        return CGSize(width: parts[0], height: parts[1])
    }

    /// Apply the reader and Settings states the environment asks for (after the keys).
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) {
        if environment["RIMU_SNAPSHOT_TRACKERS"] == "1", let id = firstNamedTrackers(in: model.reader) {
            model.reader.toggleTrackers(for: id)
        }
        if environment["RIMU_SNAPSHOT_WHY"] == "1", let id = firstWhy(in: model.reader) {
            model.reader.toggleWhy(for: id)
        }
        if environment["RIMU_SNAPSHOT_REMOTE_POPOVER"] == "1", let id = firstAlwaysLoaded(in: model.reader) {
            model.reader.toggleRemoteContent(for: id)
        }
        if let href = environment["RIMU_SNAPSHOT_LINK_HOVER"] {
            model.reader.linkHover.showNow(href)
        }
        if environment["RIMU_SNAPSHOT_TRACKER_LIST"] == "failed", let info = model.trackerList {
            var failed: TrackerListInfo = info
            failed.lastFailure = TrackerListFailure(
                at: Int64(Date().timeIntervalSince1970), reason: "HTTP 503 from the tracker list server")
            model.trackerList = failed
        }
    }

    /// The first expanded message whose note has a trackers link.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: Its id, or `nil`.
    private static func firstNamedTrackers(in reader: ReaderModel) -> UInt64? {
        reader.visibleMessages.first { message in
            guard case .loaded(let rendered) = message.body else {
                return false
            }
            let note: RemoteContentNote = RemoteContentNote(body: rendered)
            return note.place == .banner && note.trackersLink != nil
        }?.id
    }

    /// The first expanded message whose note is the sender row's button
    /// (its sender is always loaded).
    ///
    /// - Parameter reader: The reader.
    /// - Returns: Its id, or `nil`.
    private static func firstAlwaysLoaded(in reader: ReaderModel) -> UInt64? {
        reader.visibleMessages.first { message in
            guard case .loaded(let rendered) = message.body else {
                return false
            }
            return RemoteContentNote(body: rendered).place == .senderRow
        }?.id
    }

    /// The first expanded message whose note has the (i) button.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: Its id, or `nil`.
    private static func firstWhy(in reader: ReaderModel) -> UInt64? {
        reader.visibleMessages.first { message in
            guard case .loaded(let rendered) = message.body else {
                return false
            }
            return RemoteContentNote(body: rendered).items.contains(.why)
        }?.id
    }
}
