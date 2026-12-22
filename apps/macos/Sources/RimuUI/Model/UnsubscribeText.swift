import Foundation
import RimuCore

/// The wording of "Unsubscribe" (Figma "31 · Unsubscribe"): the sender
/// row's link, its confirmation popover for each way a list can be left,
/// the popover's warning for a sender the mail provider did not confirm
/// (Figma "49 · Unsubscribe, unconfirmed sender"), and the bars after a
/// request.
public enum UnsubscribeText {
    /// The link in the sender row, and the one-click button.
    public static let link: String = "Unsubscribe"
    /// What replaces the link once a request was sent to that sender.
    public static let requested: String = "Unsubscribe requested"
    /// The popover's heading.
    public static let heading: String = "UNSUBSCRIBE"
    /// The bar after a one-click request (nothing to undo).
    public static let requestSent: String = "Unsubscribe request sent"
    /// The bar after the unsubscribe email was queued (Undo while it waits).
    public static let emailSent: String = "Unsubscribe email sent"

    /// The one-click button while the request runs (it does nothing then).
    public static let sending: String = "Unsubscribing…"
    /// The one-click button after a request that failed.
    public static let tryAgain: String = "Try Again"

    /// The popover's sentence after a one-click request that failed, in
    /// place of the offer's sentence.
    ///
    /// - Parameter host: The host that was asked.
    /// - Returns: That nothing changed.
    public static func failed(host: String) -> String {
        "Couldn’t reach \(host). You are still subscribed."
    }

    /// The popover's sentence for an offer.
    ///
    /// - Parameter offer: The offer.
    /// - Returns: What pressing the button will do.
    public static func sentence(for offer: UnsubscribeOffer) -> String {
        switch offer.method {
        case .oneClick(let host):
            return "Rimu will ask \(host) to stop sending this list to \(offer.ownAddress)."
        case .email(let address):
            return "Rimu will send an unsubscribe email to \(address) from \(offer.ownAddress)."
        case .webPage(_, let host):
            return "This list can only be left on its web page at \(host). It opens in your browser."
        }
    }

    /// The popover's warning for an offer, under its sentence.
    ///
    /// The first sentence is the one the remote content note's "SENDER NOT
    /// VERIFIED" popover starts with (`RemoteContentNote`).
    ///
    /// - Parameter offer: The offer.
    /// - Returns: `nil` for a sender the mail provider confirmed; otherwise
    ///   that it did not, and what follows from that for the offer's way.
    public static func senderWarning(for offer: UnsubscribeOffer) -> String? {
        guard !offer.senderVerified else {
            return nil
        }
        let unconfirmed: String = "Your mail provider couldn’t confirm this message is from \(offer.sender)."
        switch offer.method {
        case .oneClick, .email:
            return "\(unconfirmed) Unsubscribing shows the sender that your address is in use."
        case .webPage:
            return "\(unconfirmed) Check the page’s address before you type anything there."
        }
    }

    /// The popover's button for an offer.
    ///
    /// - Parameter offer: The offer.
    /// - Returns: "Unsubscribe", "Send Email" or "Open Page".
    public static func button(for offer: UnsubscribeOffer) -> String {
        switch offer.method {
        case .oneClick:
            return link
        case .email:
            return "Send Email"
        case .webPage:
            return "Open Page"
        }
    }
}
