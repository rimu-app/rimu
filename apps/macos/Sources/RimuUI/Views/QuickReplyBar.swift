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

    /// The idle row or the open box; a saved draft of the conversation is
    /// restored into a closed box first, so the idle row can show it.
    var body: some View {
        Group {
            if let quick = reader.quickReply, quick.isOpen, quick.isEditing {
                QuickReplyBox(model: model, reader: reader, quick: quick, paneHeight: paneHeight)
            } else {
                QuickReplyIdleRow(model: model, reader: reader, draft: idleDraft)
            }
        }
        .task(id: savedDraftKey) {
            await model.loadSavedQuickReply(in: reader)
        }
    }

    /// The draft the idle row shows: a reply being written (closed) or a
    /// saved draft of the conversation not restored yet.
    private var idleDraft: QuickReplyIdleDraft? {
        switch model.currentReply(in: reader) {
        case .written(let quick):
            return QuickReplyIdleDraft(mode: quick.mode, line: quick.firstLine)
        case .saved(let entry):
            return QuickReplyIdleDraft(
                mode: entry.forwardOf == nil ? .reply : .forward, line: QuickReplyText.firstLine(of: entry.preview))
        case .nothing:
            return nil
        }
    }

    /// Changes when the conversation or its saved draft changes.
    private var savedDraftKey: String {
        guard let row = reader.state.row else {
            return ""
        }
        return "\(row.threadId)/\(model.savedQuickReplyEntry(threadID: row.threadId)?.id ?? 0)"
    }
}

/// What the idle field shows for a draft: its mode's icon and first line.
struct QuickReplyIdleDraft: Equatable {
    /// The draft's mode.
    let mode: QuickReplyMode
    /// Its first line, or `nil` when it has no text yet.
    let line: String?
}

/// The idle "Quick reply" (State=Idle, 39:132), 8 apart: the field (bg/inset,
/// radius 8, padding 7/8/7/10, 8 apart: the reply icon in text/tertiary, the
/// placeholder "Write a reply…" in Body text/tertiary, and the "r" keycap),
/// then the "Reply all" and "Forward" buttons (bg/surface, 1 pt
/// border/control, radius 8, padding 6/8/6/10, icon, Body Medium label,
/// keycap). With a draft (Figma 173:22516) the field shows the draft's mode
/// icon (text/tertiary), its first line (Body, text/secondary, one line),
/// "Draft" (Caption, text/tertiary) and the "r" keycap, and the two buttons
/// are hidden.
struct QuickReplyIdleRow: View {
    /// The main window model.
    let model: AppModel
    /// The reader whose conversation it answers.
    let reader: ReaderModel
    /// The draft shown instead of the placeholder, if any.
    let draft: QuickReplyIdleDraft?

    /// The field and the two buttons, with the keycaps where they fit
    /// beside whole titles.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(showsKeycaps: true)
            row(showsKeycaps: false)
        }
    }

    /// The field and the two buttons.
    ///
    /// - Parameter showsKeycaps: Whether they carry their keycaps.
    /// - Returns: The row; its ideal width leaves room for most of the placeholder.
    private func row(showsKeycaps: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                model.start(.reply, in: reader)
            } label: {
                HStack(spacing: 8) {
                    IconView(QuickReplyRecipientsRow.icon(for: draft?.mode ?? .reply), color: Palette.textTertiary)
                    Text(draft?.line ?? "Write a reply…")
                        .font(Typography.body)
                        .foregroundStyle(draft?.line == nil ? Palette.textTertiary : Palette.textSecondary)
                        .lineLimit(1)
                        .frame(minWidth: 0, idealWidth: Metrics.scaled(80), maxWidth: .infinity, alignment: .leading)
                        .frame(height: Metrics.scaled(18))
                    if draft != nil {
                        Text("Draft")
                            .font(Typography.caption)
                            .tracking(Typography.captionTracking)
                            .foregroundStyle(Palette.textTertiary)
                            .fixedSize()
                    }
                    if showsKeycaps {
                        Keycap(text: MailCommand.reply.keycap(in: model.keymap.preset))
                    }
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
            .help("Reply (\(MailCommand.reply.shortcutLabel(in: model.keymap.preset)))")
            .accessibilityLabel(draft?.line ?? "Write a reply")
            if draft == nil {
                button(.replyAll, title: "Reply all", icon: .replyAll, showsKeycap: showsKeycaps)
                button(.forward, title: "Forward", icon: .forward, showsKeycap: showsKeycaps)
            }
        }
    }

    /// One bordered button.
    ///
    /// - Parameters:
    ///   - command: The command it performs.
    ///   - title: The label.
    ///   - icon: The icon.
    ///   - showsKeycap: Whether it carries its keycap.
    /// - Returns: The button, with the title and the preset's key as its hover text.
    private func button(_ command: MailCommand, title: String, icon: Icon, showsKeycap: Bool) -> some View {
        let enabled: Bool = model.canPerform(command)
        let tooltip: String = "\(title) (\(command.shortcutLabel(in: model.keymap.preset)))"
        return Button {
            model.start(command, in: reader)
        } label: {
            HStack(spacing: 8) {
                IconView(icon)
                Text(title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .fixedSize()
                    .frame(height: Metrics.scaled(18))
                if showsKeycap {
                    Keycap(text: command.keycap(in: model.keymap.preset))
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 6)
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
            .opacity(enabled ? 1 : 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(tooltip)
        .accessibilityLabel(title)
    }
}
