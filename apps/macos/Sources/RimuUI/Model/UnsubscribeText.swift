import Foundation
import RimuCore

/// The wording of "Unsubscribe" (Figma "31 · Unsubscribe"): the sender
/// row's link, its confirmation popover for each way a list can be left,
/// and the bars after a request.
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
