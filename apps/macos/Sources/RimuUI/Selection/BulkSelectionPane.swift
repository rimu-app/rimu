import RimuCore
import SwiftUI

/// The reading pane with two or more conversations selected (Figma "Several
/// selected" 154:15713): a centred column, 16 apart: "N conversations
/// selected" (Title), the Bulk actions row, and the hint "esc" "clear".
struct BulkSelectionPane: View {
    /// The main window model.
    let model: AppModel

    /// The column.
    var body: some View {
        VStack(spacing: 16) {
            Text(BulkActionsState.title(count: model.list.multi.count))
                .font(Typography.title)
                .tracking(Typography.titleTracking)
                .foregroundStyle(Palette.textPrimary)
                .frame(height: Metrics.scaled(22))
            BulkActionsRow(model: model, state: model.bulkState)
            HStack(spacing: 5) {
                Keycap(text: "esc")
                Text("clear")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.surface)
    }
}

/// The Figma "Bulk actions" (153:322): buttons 8 apart, each bg/surface with
/// a 1 pt border/control outline, radius 8, padding 6/8/6/10, 8 apart inside:
/// a 16 pt icon, the label (Body Medium) and its keycap. Move is at 40 %
/// opacity and does nothing across accounts.
struct BulkActionsRow: View {
    /// The main window model.
    let model: AppModel
    /// The labels and Move's state.
    let state: BulkActionsState

    /// The buttons.
    var body: some View {
        let preset: KeymapPreset = model.keymap.preset
        return HStack(spacing: 8) {
            button(.archive, "Archive", MailCommand.archive.keycap(in: preset), .archive)
            button(.trash, "Delete", MailCommand.trash.keycap(in: preset), .trash)
            button(.folder, "Move", MailCommand.move.keycap(in: preset), .move)
                .opacity(state.moveEnabled ? 1 : 0.4)
                .disabled(!state.moveEnabled)
            button(.mail, state.markTitle, state.markKey(in: preset), state.allRead ? .markUnread : .markRead)
            button(.star, state.starTitle, MailCommand.toggleStar.keycap(in: preset), .toggleStar)
        }
    }

    /// One button.
    ///
    /// - Parameters:
    ///   - icon: Its icon.
    ///   - title: Its label.
    ///   - key: Its keycap.
    ///   - command: What it does.
    /// - Returns: The button.
    private func button(_ icon: Icon, _ title: String, _ key: String, _ command: MailCommand) -> some View {
        Button {
            Task { await model.perform(command) }
        } label: {
            HStack(spacing: 8) {
                IconView(icon, size: Metrics.scaled(16))
                Text(title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(height: Metrics.scaled(18))
                Keycap(text: key)
            }
            .padding(.top, 6)
            .padding(.bottom, 6)
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }
}
