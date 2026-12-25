import Foundation
import Observation

/// The blocked senders, for Settings › Rules and the row menu's "Block
/// Sender" / "Unblock Sender", read from the core (`blockedSenders`), with
/// the list's "Filter senders" text (rules in `SenderFilter`). New mail from
/// these addresses goes to Spam when Rimu receives it.
@MainActor
@Observable
public final class BlockedSendersModel {
    /// The blocked addresses, lower-cased, A to Z (`SenderFilter.sorted`).
    /// Settable inside the module for development snapshots' in-memory samples.
    public internal(set) var addresses: [String] = []
    /// The sender whose removal failed, shown as a banner until a removal works.
    public internal(set) var removalFailure: String?
    /// The "Filter senders" text; forgotten when the pane closes (`paneClosed()`).
    public var filterText: String = ""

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

    /// Whether an address is blocked (case does not matter).
    ///
    /// - Parameter address: The address.
    /// - Returns: `true` when it is on the list as last read.
    public func isBlocked(_ address: String) -> Bool {
        let wanted: String = address.trimmingCharacters(in: .whitespaces).lowercased()
        return addresses.contains { $0.lowercased() == wanted }
    }

    /// Read the list off the main thread and sort it; a failure keeps the old
    /// list. The filter text is kept.
    ///
    /// - Returns: Why it could not be read; `nil` when it was.
    @discardableResult
    public func load() async -> Error? {
        let service: MailService = self.service
        do {
            let loaded: [String] = try await Background.run { try service.blockedSenders() }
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
}
