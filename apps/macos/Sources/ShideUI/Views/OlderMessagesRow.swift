import SwiftUI

/// The Figma "Older messages" row (93:8400) at the top of a mail tab's thread
/// card while it shows one message: bg/window, a 1 pt bottom border/subtle,
/// padding 9/16/9/16, 8 apart, 41 high. Up to three 22 pt sender avatars
/// overlapping by 6, "4 more messages in this thread" (Callout,
/// text/secondary, filling), the date range (Caption, text/tertiary) and the
/// "Show thread" link (Body Medium, text/accent).
struct OlderMessagesRow: View {
    /// The text, date range and avatars.
    let summary: OlderMessagesSummary
    /// Shows the whole conversation.
    let onShowThread: () -> Void

    /// The row.
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: -6) {
                ForEach(Array(summary.avatarInitials.enumerated()), id: \.offset) { _, initials in
                    StackedAvatar(initials: initials)
                }
            }
            Text(summary.text)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 16)
            if let range = summary.dateRange {
                Text(range)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .frame(height: 14)
            }
            Button(action: onShowThread) {
                Text("Show thread")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textAccent)
                    .frame(height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(
            Palette.window,
            in: UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10, style: .continuous)
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1).offset(y: 1)
        }
        .padding(.bottom, 1)
    }
}

/// One avatar of the row's stack: a 22 pt circle in bg/inset with a 2 pt
/// bg/window ring, initials in Medium 7.5 text/secondary.
struct StackedAvatar: View {
    /// The sender's initials.
    let initials: String

    /// The avatar.
    var body: some View {
        Text(initials)
            .font(.system(size: 7.5, weight: .medium))
            .foregroundStyle(Palette.textSecondary)
            .frame(width: 22, height: 22)
            .background(Palette.inset, in: Circle())
            .overlay(Circle().strokeBorder(Palette.window, lineWidth: 2))
            .accessibilityHidden(true)
    }
}
