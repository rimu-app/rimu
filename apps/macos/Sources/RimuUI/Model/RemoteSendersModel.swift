import Foundation
import Observation

/// The senders whose remote content always loads, for Settings › Remote
/// content, read from the core (`remoteSenders`), with the pane's
/// "Filter senders" text (rules in `SenderFilter`).
@MainActor
@Observable
public final class RemoteSendersModel {
    /// The senders' addresses, A to Z ignoring case (`SenderFilter.sorted`).
    /// Settable inside the module for development snapshots' in-memory samples.
    public internal(set) var addresses: [String] = []
    /// The sender whose removal failed, shown as a banner until a removal works.
    public internal(set) var removalFailure: String?
    /// The "Filter senders" text; forgotten when the pane closes (`paneClosed()`).
    public var filterText: String = ""
    /// Bumped to give the filter field the keyboard (development snapshots).
    public internal(set) var filterFocusToken: Int = 0

    /// The Danger banner for a failed removal: "Couldn't remove <address>",
    /// "Nothing was changed.", "Retry".
    public var removalFailureBanner: BannerContent? {
        removalFailure.map {
            BannerContent(kind: .danger, title: "Couldn't remove \($0)", detail: "Nothing was changed.", action: "Retry")
        }
    }

    /// The senders the list shows: those matching `filterText`, A to Z.
    public var visibleAddresses: [String] {
        SenderFilter.matches(addresses, query: filterText)
    }

    /// Whether the "Filter senders" field shows (more than 8 senders, or text typed).
    public var showsFilterField: Bool {
        SenderFilter.showsField(senderCount: addresses.count, query: filterText)
    }

    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create the model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// Read the list off the main thread and sort it; a failure keeps the old
    /// list. The filter text is kept.
    ///
    /// - Returns: Why it could not be read; `nil` when it was.
    @discardableResult
    public func load() async -> Error? {
        let service: MailService = self.service
        do {
            let loaded: [String] = try await Background.run { try service.remoteSenders() }
            addresses = SenderFilter.sorted(loaded)
            return nil
        } catch {
            return error
        }
    }

    /// The pane closed: forget the filter text.
    public func paneClosed() {
        filterText = ""
    }

    /// Give the filter field the keyboard (development snapshots).
    func focusFilter() {
        filterFocusToken += 1
    }
}
