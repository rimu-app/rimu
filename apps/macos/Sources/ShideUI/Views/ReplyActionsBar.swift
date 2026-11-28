import SwiftUI

/// The Figma "Reply actions": Reply, Reply all and Forward as bordered
/// buttons (radius 8, bg/surface, border/strong, padding 6/8/6/10), each with
/// its icon, a Body Medium label and its keycap, 8 apart.
///
/// Forward is shown but disabled until it is built. No quick-reply field:
/// replies open their own compose window.
struct ReplyActionsBar: View {
    /// The main window model.
    let model: AppModel

    /// Three buttons.
    var body: some View {
        HStack(spacing: 8) {
            button(.reply, title: "Reply", icon: .reply, tooltip: "Reply (R)")
            button(.replyAll, title: "Reply all", icon: .replyAll, tooltip: "Reply all (A)")
            button(.forward, title: "Forward", icon: .forward, tooltip: AppModel.forwardNotBuilt)
            Spacer(minLength: 0)
        }
    }

    /// One reply button.
    ///
    /// - Parameters:
    ///   - command: The command it performs.
    ///   - title: The label.
    ///   - icon: The icon.
    ///   - tooltip: The hover text.
    /// - Returns: The button.
    private func button(_ command: MailCommand, title: String, icon: Icon, tooltip: String) -> some View {
        let enabled: Bool = model.canPerform(command)
        return Button {
            Task { await model.perform(command) }
        } label: {
            HStack(spacing: 8) {
                IconView(icon)
                Text(title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(height: 18)
                Keycap(text: command.shortcutLabel.lowercased())
            }
            .padding(.top, 6)
            .padding(.bottom, 6)
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderStrong, lineWidth: 1))
            .opacity(enabled ? 1 : 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(tooltip)
        .accessibilityLabel(title)
    }
}
