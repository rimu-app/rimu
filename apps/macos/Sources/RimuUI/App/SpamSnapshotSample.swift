import Foundation

/// Development aid for photographing the undo bars of "Move to Spam", "Not
/// Spam" and blocked senders: `RIMU_SNAPSHOT_SPAM_TOAST=spam` (or `inbox`,
/// `blocked`, `unblocked`) shows the bar without moving or blocking anything
/// (use `RIMU_SNAPSHOT_SETTLE=1`); its Undo is not meant to be used.
@MainActor
enum SpamSnapshotSample {
    /// The sender the Figma frames block.
    private static let sender: String = "deals@megashop.example"

    /// Show the bar the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) {
        let offer: UndoOffer?
        switch environment["RIMU_SNAPSHOT_SPAM_TOAST"] {
        case "spam":
            offer = UndoOffer(kind: .move(.group([]), messageID: 0), label: SpamAction.moveToSpam.doneLabel)
        case "inbox":
            offer = UndoOffer(kind: .move(.group([]), messageID: 0), label: SpamAction.notSpam.doneLabel)
        case "blocked":
            offer = UndoOffer(
                kind: .senderBlock(address: sender, wasBlocked: false, inSettings: false),
                label: BlockedSenderText.blocked(sender))
        case "unblocked":
            offer = UndoOffer(
                kind: .senderBlock(address: sender, wasBlocked: true, inSettings: false),
                label: BlockedSenderText.unblocked(sender))
        default:
            // Any other value, or none: no bar.
            offer = nil
        }
        if let offer {
            model.undo.present(offer)
        }
    }
}
