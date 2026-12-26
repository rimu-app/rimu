import RimuCore
import SwiftUI

/// The thread actions at the right of the thread header: archive, trash
/// ("Move to Trash", or "Delete for Good…" in Trash), spam ("Move to Spam", or "Not Spam" in a Spam folder; Figma 481:56284),
/// snooze ("Snooze", or "Unsnooze" for a snoozed conversation; a clock,
/// Figma 496:59631, whose menu hangs under it), star and mark unread, as 28 pt icon buttons 2 apart,
/// with short titles under them where the window shows titles.
///
/// The actions go through the row's own mailbox; when the core knows none,
/// the buttons are disabled and their tooltip says why.
struct MessageActionsBar: View {
    /// The main window model.
    let model: AppModel
    /// The open message.
    let row: MessageRow
    /// Whether the snooze menu hangs under this bar's clock: not under the
    /// thread header's while the pinned header shows.
    var placesSnoozeMenu: Bool = true

    /// The icon buttons.
    var body: some View {
        let places: Bool = placesSnoozeMenu
        HStack(spacing: 2) {
            button(.archive, title: "Archive", caption: "Archive", icon: .archive)
            button(.trash, title: model.trashTitle, caption: "Delete", icon: .trash)
            button(.spam, title: model.spamTitle, caption: model.spamState.action.caption, icon: .spam)
            button(.snooze, title: model.snoozeTitle, caption: model.snoozeTitle, icon: .clock)
                .menuOpenerAccessibility(isOpen: model.snoozePicker != nil)
                .onGeometryChange(for: CGRect?.self, of: { places ? $0.frame(in: .global) : nil }) { frame in
                    if let frame {
                        model.snoozeButtonFrame = frame
                    }
                }
            button(
                .toggleStar,
                title: row.isStarred ? "Unstar" : "Star",
                caption: row.isStarred ? "Unstar" : "Star",
                icon: .star,
                color: row.isStarred ? Palette.warning : Palette.textSecondary
            )
            button(.markUnread, title: "Mark Unread", caption: "Mark Unread", icon: .mail)
        }
    }

    /// One icon button for a command.
    ///
    /// - Parameters:
    ///   - command: The command it performs.
    ///   - title: The accessible title.
    ///   - caption: The title under the icon where titles show.
    ///   - icon: The icon.
    ///   - color: The icon's line colour.
    /// - Returns: The button with its tooltip.
    private func button(
        _ command: MailCommand, title: String, caption: String, icon: Icon, color: Color = Palette.textSecondary
    ) -> some View {
        let key: String = command.shortcutLabel(in: model.keymap.preset)
        let named: String = key.isEmpty ? title : "\(title) (\(key))"
        let tooltip: String
        if row.mailboxId == nil {
            tooltip = AppModel.noMailboxForActions
        } else {
            // A command that cannot run on this message says why ("This account has no Spam folder").
            tooltip = model.canPerform(command) ? named : (model.unavailableReason(command) ?? named)
        }
        return IconButton(icon: icon, title: title, tooltip: tooltip, caption: caption, color: color) {
            model.start(command)
        }
        .disabled(!model.canPerform(command))
    }
}
