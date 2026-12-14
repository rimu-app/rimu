import SwiftUI

/// The Figma "Activity progress" (137:226): bg/surface, a 1 pt border/subtle
/// outline, radius 8, padding 10/12/12/12, 8 apart, 60 high. The top line:
/// the account icon, the account (Body Medium), the task (Body,
/// text/secondary, filling) and the counts (Caption, text/tertiary); below a
/// 4 pt bg/inset track (radius 2) filled with accent/default for the share done.
/// An operation without an account (indexing meaning) has no icon slot and
/// no name: its task leads the line in the name's style.
struct ActivityProgressView: View {
    /// The operation.
    let operation: ActivityOperation
    /// The account's sidebar position for its icon.
    let dotIndex: Int?

    /// The card.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let accountName = operation.accountName {
                    if let dotIndex {
                        AccountIconView(index: dotIndex)
                    } else {
                        Color.clear.frame(width: 16, height: 16)
                    }
                    Text(accountName)
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                    Text(operation.task.title)
                        .font(Typography.body)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(operation.task.title)
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(operation.counts())
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(height: Metrics.scaled(18))
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Palette.inset)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Palette.accent)
                        .frame(width: proxy.size.width * operation.fraction)
                }
            }
            .frame(height: 4)
        }
        .padding(.top, 10)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(height: Metrics.scaled(60), alignment: .top)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1)
        )
    }
}
