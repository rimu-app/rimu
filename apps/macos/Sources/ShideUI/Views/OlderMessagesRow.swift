import SwiftUI

/// The Figma "Older messages" row (11:915), the first row of a long
/// thread's card: 41 high with its 1 pt bottom border/subtle, bg/window,
/// padding 9/16, 8 apart; up to three 22 pt avatars of the most recent
/// distinct senders overlapping by 6 (bg/inset with a 2 pt bg/window ring,
/// initials Medium 7.5625 text/secondary), "N earlier messages" (Callout,
/// text/secondary, filling), the date range (Caption, text/tertiary) and a
/// 14 pt chevron-down (text/tertiary). A click, or Return while it has the
/// keyboard, shows the folded messages.
struct OlderMessagesRow: View {
    /// What it says.
    let summary: FoldedMessagesSummary
    /// Shows the folded messages.
    let onUnfold: () -> Void

    /// The row.
    var body: some View {
        Button(action: onUnfold) {
            HStack(spacing: 8) {
                HStack(spacing: -6) {
                    ForEach(Array(summary.avatarInitials.enumerated()), id: \.offset) { _, initials in
                        Text(initials)
                            .font(.system(size: 7.5625, weight: .medium))
                            .foregroundStyle(Palette.textSecondary)
                            .frame(width: 22, height: 22)
                            .background(Palette.inset, in: Circle())
                            .overlay(Circle().strokeBorder(Palette.window, lineWidth: 2))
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
                        .frame(height: 14)
                }
                IconView(.chevronDown, size: 14, color: Palette.textTertiary)
                    .frame(width: 14, height: 14)
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 16)
            .frame(height: 40)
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
