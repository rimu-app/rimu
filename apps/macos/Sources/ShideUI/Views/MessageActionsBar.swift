import ShideCore
import SwiftUI

/// Archive, trash, star and unread buttons for the open message.
///
/// In search results the buttons are disabled and their tooltip says why.
/// A seam for reply, reply all and forward once compose exists.
struct MessageActionsBar: View {
    /// The main window model.
    let model: AppModel
    /// The open message.
    let row: MessageRow

    /// The icon buttons.
    var body: some View {
        HStack(spacing: 2) {
            button(.archive, title: "Archive", systemImage: "archivebox")
            button(.trash, title: "Move to Trash", systemImage: "trash")
            button(
                .toggleStar,
                title: row.isStarred ? "Unstar" : "Star",
                systemImage: row.isStarred ? "star.fill" : "star"
            )
            button(.markUnread, title: "Mark Unread", systemImage: "envelope.badge")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Palette.textSecondary)
    }

    /// One icon button for a command.
    ///
    /// - Parameters:
    ///   - command: The command it performs.
    ///   - title: The accessible title.
    ///   - systemImage: The SF Symbol.
    /// - Returns: The button with its tooltip.
    private func button(_ command: MailCommand, title: String, systemImage: String) -> some View {
        let available: Bool = model.canPerform(command)
        let tooltip: String = model.list.isSearch
            ? AppModel.searchActionsUnavailable
            : "\(title) (\(command.shortcutLabel))"
        return Button {
            Task { await model.perform(command) }
        } label: {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .frame(width: 26, height: 24)
        }
        .disabled(!available)
        .help(tooltip)
    }
}
