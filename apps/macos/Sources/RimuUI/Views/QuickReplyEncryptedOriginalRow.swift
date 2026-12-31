import SwiftUI

/// The quick reply's row about the original of an encrypted message (Figma
/// "Encrypted original", 650:86809), above the recipients and laid out as
/// the context row: 28 high, bg/inset, padding 6/12, 8 apart. Left out: a
/// lock (text/tertiary), "Encrypted · original left out" (Callout,
/// text/secondary, filling) and "Include unencrypted" (Callout,
/// text/accent; "Include" in an encrypted answer). Included in an
/// unencrypted answer: "Original included · not encrypted" and "Remove".
struct QuickReplyEncryptedOriginalRow: View {
    /// Whether the original is in the draft.
    let isIncluded: Bool
    /// The title of the link that puts it in.
    let includeTitle: String
    /// Whether the row is the box's first, which has the box's round corners.
    let isFirst: Bool
    /// Puts the original in, or takes it out.
    let onToggle: () -> Void

    /// The row.
    var body: some View {
        HStack(spacing: 8) {
            if !isIncluded {
                IconView(.lock, color: Palette.textTertiary)
            }
            Text(isIncluded ? EncryptedOriginalText.included : EncryptedOriginalText.leftOut)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(isIncluded ? ForwardedCaption.removeTitle : includeTitle, action: onToggle)
                .buttonStyle(.plain)
                .font(Typography.callout)
                .foregroundStyle(Palette.textAccent)
        }
        .frame(height: Metrics.scaled(16))
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(Palette.inset)
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: isFirst ? 9 : 0, topTrailingRadius: isFirst ? 9 : 0, style: .continuous))
    }
}
