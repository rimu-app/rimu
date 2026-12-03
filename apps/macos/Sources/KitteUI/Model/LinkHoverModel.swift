import Foundation
import Observation
import KitteCore

/// The link destination label's state for one reader (the mailbox tab's or
/// a mail tab's): the message web views report the link under the pointer
/// or keyboard focus, and the label shows it after 0.3 s. It hides at once
/// when the pointer leaves the link; moving straight to another link while
/// the label shows updates it without a new wait.
@MainActor
@Observable
public final class LinkHoverModel {
    /// The destination the label shows, or `nil` when it is hidden.
    public private(set) var shown: LinkDestination?
    /// The wait before showing.
    @ObservationIgnored private let delay: Duration
    /// Removes tracking parameters (the core's `cleanLink`).
    @ObservationIgnored private let clean: (String) -> CleanedLink
    /// The pending show.
    @ObservationIgnored private var pending: Task<Void, Never>?

    /// The default wait before the label shows.
    public static let defaultDelay: Duration = .milliseconds(300)

    /// Create the state.
    ///
    /// - Parameters:
    ///   - delay: The wait before the label shows.
    ///   - clean: Removes tracking parameters; the core's `cleanLink` by default.
    public init(delay: Duration = LinkHoverModel.defaultDelay, clean: @escaping (String) -> CleanedLink = { cleanLink(url: $0) }) {
        self.delay = delay
        self.clean = clean
    }

    /// Take a report from a message web view.
    ///
    /// - Parameter href: The absolute address of the link now under the
    ///   pointer or focus, or `nil` when there is none. Anything but an
    ///   `http` or `https` address hides the label.
    public func report(_ href: String?) {
        pending?.cancel()
        pending = nil
        guard let href, let destination = LinkDestination.make(href: href, clean: clean) else {
            shown = nil
            return
        }
        if shown != nil {
            shown = destination
            return
        }
        let delay: Duration = self.delay
        pending = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            self?.shown = destination
        }
    }

    /// Hide the label and drop a pending show (another conversation, an
    /// empty reader).
    public func clear() {
        pending?.cancel()
        pending = nil
        shown = nil
    }

    /// Show a destination at once (development snapshots).
    ///
    /// - Parameter href: The link's absolute address.
    public func showNow(_ href: String) {
        pending?.cancel()
        pending = nil
        shown = LinkDestination.make(href: href, clean: clean)
    }
}
