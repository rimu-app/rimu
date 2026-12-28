import Foundation
import RimuCore

/// Development aid for photographing "Unsubscribe" (Figma "31 ·
/// Unsubscribe") on the open message, in memory only: nothing is asked of
/// the core and nothing is sent. `RIMU_SNAPSHOT_UNSUBSCRIBE=` takes
///
/// - `link`: the link in the sender row;
/// - `one-click`, `email`, `page`: the link with its popover open for that way;
/// - `hover`, `pressed`: the one-click popover with its button drawn as
///   under the pointer or held down;
/// - `sending`, `failed`: the one-click popover while its request runs
///   and after one that failed;
/// - `requested`: "Unsubscribe requested" in place of the link;
/// - `request-sent`, `email-sent`: that, with the bar of a one-click
///   request or of the queued email (use `RIMU_SNAPSHOT_SETTLE=1`; the
///   bar's Undo is not meant to be used).
///
/// `RIMU_SNAPSHOT_UNSUBSCRIBE_UNVERIFIED=1` draws the same state for a
/// sender the mail provider did not confirm (Figma "49 · Unsubscribe,
/// unconfirmed sender"): the popover gains its warning.
///
/// Open a message first (`RIMU_SNAPSHOT_KEYS=j`).
@MainActor
enum UnsubscribeSnapshotSample {
    /// The frames' list sender.
    private static let sender: String = "hello@northside.example"
    /// The frames' user address.
    private static let ownAddress: String = "gleb@personal.example"

    /// Show the state the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) {
        guard let name = environment["RIMU_SNAPSHOT_UNSUBSCRIBE"], let messageID = model.reader.state.row?.id else {
            return
        }
        let method: UnsubscribeMethod
        switch name {
        case "email", "email-sent":
            method = .email(address: "leave@northside.example")
        case "page":
            method = .webPage(url: "https://northside.example/leave", host: "northside.example")
        default:
            // Every other state is drawn with the one-click offer.
            method = .oneClick(host: "northside.example")
        }
        let senderVerified: Bool = environment["RIMU_SNAPSHOT_UNSUBSCRIBE_UNVERIFIED"] != "1"
        model.unsubscribe.offers[messageID] = UnsubscribeOffer(
            sender: sender, ownAddress: ownAddress, method: method, senderVerified: senderVerified)
        switch name {
        case "one-click", "email", "page":
            model.reader.toggleUnsubscribe(for: messageID)
        case "hover":
            model.reader.toggleUnsubscribe(for: messageID)
            PopoverButtonStyle.snapshotLook = .hovered
        case "pressed":
            model.reader.toggleUnsubscribe(for: messageID)
            PopoverButtonStyle.snapshotLook = .pressed
        case "sending":
            model.reader.toggleUnsubscribe(for: messageID)
            model.unsubscribe.sending.insert(messageID)
        case "failed":
            model.reader.toggleUnsubscribe(for: messageID)
            model.reader.unsubscribeFailed = true
        case "requested":
            model.unsubscribe.requestedSenders.append(sender)
        case "request-sent":
            model.unsubscribe.requestedSenders.append(sender)
            model.undo.announce(UndoOffer(kind: .done, label: UnsubscribeText.requestSent))
        case "email-sent":
            model.unsubscribe.requestedSenders.append(sender)
            model.undo.present(UndoOffer(kind: .unsubscribeEmail(outboxID: 0, sender: sender), label: UnsubscribeText.emailSent))
        default:
            // `link`, or an unknown value: the link alone.
            break
        }
    }
}
