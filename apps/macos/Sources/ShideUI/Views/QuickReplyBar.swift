import SwiftUI

/// The Figma "Quick reply" under a conversation (component 39:208): the
/// idle row, or the open box (`QuickReplyBox`) while a reply is written.
/// It replaces the three "Reply actions" buttons, in mail tabs too.
struct QuickReplyBar: View {
    /// The main window model.
    let model: AppModel
    /// The reader whose conversation it answers.
    let reader: ReaderModel
    /// The reading pane's visible height (the body grows to half of it).
    let paneHeight: CGFloat

    /// The idle row or the open box.
    var body: some View {
        if let quick = reader.quickReply, quick.isOpen, quick.isEditing {
            QuickReplyBox(model: model, reader: reader, quick: quick, paneHeight: paneHeight)
        } else {
            QuickReplyIdleRow(model: model, draftLine: draftLine)
        }
    }

    /// The first line of a reply being written or saved for this conversation.
    private var draftLine: String? {
        if let quick = reader.quickReply, let line = quick.firstLine {
            return line
        }
        return reader.state.row.flatMap { model.savedQuickReplyLine(threadID: $0.threadId) }
    }
}

/// The idle "Quick reply" (State=Idle, 39:132), 8 apart: the field (bg/inset,
/// radius 8, padding 7/8/7/10, 8 apart: the reply icon in text/tertiary, the
/// placeholder "Write a reply…" in Body text/tertiary, or a saved draft's
/// first line in text/secondary, and the "r" keycap), then the "Reply all"
/// and "Forward" buttons (bg/surface, 1 pt border/strong, radius 8, padding
/// 6/8/6/10, icon, Body Medium label, keycap).
struct QuickReplyIdleRow: View {
    /// The main window model.
    let model: AppModel
    /// A saved draft's first line, shown instead of the placeholder.
    let draftLine: String?

    /// The field and the two buttons.
    var body: some View {
        HStack(spacing: 8) {
            Button {
                Task { await model.perform(.reply) }
            } label: {
                HStack(spacing: 8) {
                    IconView(.reply, color: Palette.textTertiary)
                    Text(draftLine ?? "Write a reply…")
                        .font(Typography.body)
                        .foregroundStyle(draftLine == nil ? Palette.textTertiary : Palette.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 18)
                    Keycap(text: "r")
                }
                .padding(.top, 7)
                .padding(.bottom, 7)
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .background(Palette.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canPerform(.reply))
            .help("Reply (R)")
            .accessibilityLabel(draftLine ?? "Write a reply")
            button(.replyAll, title: "Reply all", icon: .replyAll, tooltip: "Reply all (A)")
            button(.forward, title: "Forward", icon: .forward, tooltip: "Forward (F)")
        }
    }

    /// One bordered button.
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
