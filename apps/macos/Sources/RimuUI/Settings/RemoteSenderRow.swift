import SwiftUI

/// A sender row: padding 10/14/10/12, 10 apart; the address (Body,
/// text/primary, filling) and "Remove" (Body Medium, text/accent); a 1 pt
/// bottom border/subtle except on the last row.
struct RemoteSenderRow: View {
    /// The sender's address.
    let address: String
    /// Whether it is the last row (no divider).
    let isLast: Bool
    /// Removes the sender's rule.
    let onRemove: () -> Void

    /// The row.
    var body: some View {
        HStack(spacing: 10) {
            Text(address)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Metrics.scaled(18))
            Button(action: onRemove) {
                Text("Remove")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textAccent)
                    .frame(height: Metrics.scaled(18))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(address)")
        }
        .padding(.top, 10)
        .padding(.trailing, 14)
        .padding(.bottom, isLast ? 10 : 11)
        .padding(.leading, 12)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle().fill(Palette.borderSubtle).frame(height: 1)
            }
        }
    }
}

/// The list's only row when the filter matches no sender (Figma 236:32140):
/// "No matches" (Body, text/tertiary), padding 10/14/10/12, 38 high, no Remove.
struct RemoteSenderNoMatchesRow: View {
    /// The row.
    var body: some View {
        Text("No matches")
            .font(Typography.body)
            .foregroundStyle(Palette.textTertiary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Metrics.scaled(18))
            .padding(.top, 10)
            .padding(.trailing, 14)
            .padding(.bottom, 10)
            .padding(.leading, 12)
    }
}
