import SwiftUI

/// The Figma "Older messages" row (11:915), the first row of a long
/// thread's card: 41 high with its 1 pt bottom border/subtle, bg/window,
/// padding 9/16, 8 apart; up to three 22 pt avatars of the most recent
/// distinct senders overlapping by 6 (bg/inset with a 2 pt bg/window ring,
/// initials Medium 7.5625 text/secondary; the senders' colours while sender
/// avatars are on), "N earlier messages" (Callout,
/// text/secondary, filling), the date range (Caption, text/tertiary) and a
/// 14 pt chevron-down (text/tertiary). A click, or Return while it has the
/// keyboard, shows the folded messages.
struct OlderMessagesRow: View {
    /// What it says.
    let summary: FoldedMessagesSummary
    /// Whether the avatars have the senders' colours (sender avatars on;
    /// initials only at 22, as in "Avatars · colours").
    var coloredAvatars: Bool = false
    /// Shows the folded messages.
    let onUnfold: () -> Void

    /// The row.
    var body: some View {
        Button(action: onUnfold) {
            HStack(spacing: 8) {
                HStack(spacing: -6) {
                    ForEach(Array(zip(summary.avatarInitials, summary.avatarSenders).enumerated()), id: \.offset) {
                        _, pair in
                        SenderAvatar(sender: pair.1, size: Metrics.scaled(22), style: coloredAvatars ? .colored : .plain(pair.0))
                            .overlay(Circle().strokeBorder(Palette.window, lineWidth: 2))
                    }
                }
                Text(summary.text)
                    .font(Typography.callout)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Metrics.scaled(16))
                if let range = summary.dateRange {
                    Text(range)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .frame(height: Metrics.scaled(14))
                }
                IconView(.chevronDown, size: Metrics.scaled(14), color: Palette.textTertiary)
                    .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 16)
            .frame(height: Metrics.scaled(40))
            // The row is the card's first child, so its fill follows the card's 10 pt top corners.
            .background(
                Palette.window,
                in: UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.return) {
            onUnfold()
            return .handled
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1).offset(y: 1)
        }
        .padding(.bottom, 1)
        .accessibilityLabel(summary.text)
    }
}
