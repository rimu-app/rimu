import Foundation
import Observation
import RimuCore

/// What the reader knows about leaving mailing lists: each opened message's
/// offer, as the core decides it (`unsubscribeOffer`: one sender that is
/// not the user, outside Spam, Sent and Drafts, with a usable
/// List-Unsubscribe header; the offer's `senderVerified` says whether the
/// mail provider confirmed that sender, and the popover warns when it did
/// not), and the senders a request was already sent to, which show
/// "Unsubscribe requested" instead of the link.
@MainActor
@Observable
public final class UnsubscribeModel {
    /// What the sender row shows for a message.
    public enum LinkState: Equatable {
        /// The "Unsubscribe" link.
        case link(UnsubscribeOffer)
        /// The text "Unsubscribe requested".
        case requested
    }

    /// What an open confirmation popover shows.
    public enum PopoverPhase: Equatable {
        /// The offer's sentence and its button.
        case confirm
        /// The one-click request is running: the button reads "Unsubscribing…" and does nothing.
        case sending
        /// The one-click request failed: the sentence says so and the button reads "Try Again".
        case failed
    }

    /// The offers of the messages asked about so far; a message without one is absent.
    /// Settable inside the module for development snapshots' in-memory samples.
    public internal(set) var offers: [UInt64: UnsubscribeOffer] = [:]
    /// The senders a request was sent to, lower-cased.
    public internal(set) var requestedSenders: Set<String> = []
    /// The messages whose request is being sent now (their button does nothing meanwhile).
    public internal(set) var sending: Set<UInt64> = []

    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create the model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// What the sender row shows for a message.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: The link, the "requested" text, or `nil` for a message with no offer.
    public func state(for messageID: UInt64) -> LinkState? {
        guard let offer = offers[messageID] else {
            return nil
        }
        return requestedSenders.contains(offer.sender.lowercased()) ? .requested : .link(offer)
    }

    /// What a message's open popover shows.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - failed: Whether the popover's last request failed (`ReaderModel.unsubscribeFailed`).
    /// - Returns: `sending` while the message's request runs, else `failed` or `confirm`.
    public func popoverPhase(for messageID: UInt64, failed: Bool) -> PopoverPhase {
        if sending.contains(messageID) {
            return .sending
        }
        return failed ? .failed : .confirm
    }

    /// Read the senders a request was sent to; a failure keeps the old set.
    public func load() async {
        let service: MailService = self.service
        if let loaded = try? await Background.run({ try service.unsubscribeRequestedSenders() }) {
            requestedSenders = Set(loaded.map { $0.lowercased() })
        }
    }

    /// Ask the core for a message's offer, once per message; a failure (a
    /// row that is not a stored message, such as one waiting in the Outbox)
    /// counts as no offer.
    ///
    /// - Parameter messageID: The message.
    public func loadOffer(for messageID: UInt64) async {
        guard offers[messageID] == nil else {
            return
        }
        let service: MailService = self.service
        let offer: UnsubscribeOffer? = (try? await Background.run { try service.unsubscribeOffer(messageId: messageID) }) ?? nil
        if let offer {
            offers[messageID] = offer
        }
    }

    /// Note that a request went to a sender, or that it was taken back.
    ///
    /// - Parameters:
    ///   - sender: The sender's address.
    ///   - requested: Whether a request is out.
    func mark(_ sender: String, requested: Bool) {
        if requested {
            requestedSenders.insert(sender.lowercased())
        } else {
            requestedSenders.remove(sender.lowercased())
        }
    }
}
