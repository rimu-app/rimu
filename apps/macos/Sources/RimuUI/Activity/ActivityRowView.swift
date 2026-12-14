import SwiftUI

/// The Figma "Activity row" (137:225): 30 high, padding 6/12, 10 apart,
/// radius 8. The time (Caption, text/tertiary, 52 wide), a 14 pt status
/// icon, the account icon (none for an entry of no account), the text (Body, one line, truncating) and the
/// result on the right (Caption, text/tertiary). An error's text is
/// status/danger and its right-hand side is the "Details" link (text/accent),
/// "Hide" while the details are open, when the row gets bg/hover; an error
/// with a short reason instead of details shows the reason there (text/accent).
struct ActivityRowView: View {
    /// The entry.
    let entry: ActivityEntry
    /// The account's sidebar position for its icon; `nil` leaves the slot empty.
    let dotIndex: Int?
    /// Whether the details are open.
    let isExpanded: Bool
    /// Opens or closes the details.
    let onToggleDetails: () -> Void

    /// The row.
    var body: some View {
        HStack(spacing: 10) {
            Text(ActivityFormat.time(entry.time))
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .monospacedDigit()
                .foregroundStyle(Palette.textTertiary)
                .frame(width: Metrics.scaled(52), height: Metrics.scaled(14), alignment: .leading)
            statusIcon
            dot
            Text(entry.text)
                .font(Typography.body)
                .foregroundStyle(textColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .frame(height: Metrics.scaled(30))
        .background(isExpanded ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The account icon, an empty 16 pt slot for an account no longer there,
    /// or nothing for an entry that belongs to no account (tracker list
    /// updates, Figma 201:24178: the text follows the icon 10 after it).
    @ViewBuilder
    private var dot: some View {
        if let dotIndex {
            AccountIconView(index: dotIndex)
        } else if entry.accountID != nil {
            Color.clear.frame(width: 16, height: 16)
        }
    }

    /// icon/check status/success, icon/refresh text/accent or icon/alert status/danger.
    @ViewBuilder
    private var statusIcon: some View {
        switch entry.status {
        case .done:
            IconView(.check, size: Metrics.scaled(14), color: Palette.success)
        case .running:
            IconView(.refresh, size: Metrics.scaled(14), color: Palette.textAccent)
        case .error:
            IconView(.alert, size: Metrics.scaled(14), color: Palette.danger)
        }
    }

    /// text/primary, or status/danger for an error.
    private var textColor: Color {
        switch entry.status {
        case .done, .running:
            return Palette.textPrimary
        case .error:
            return Palette.danger
        }
    }

    /// The result, or for an error with details the "Details" / "Hide" link;
    /// an error without details shows its short reason in text/accent (a
    /// rule's "Label Finance not found", Figma 370:45431).
    @ViewBuilder
    private var trailing: some View {
        switch entry.status {
        case .error:
            if entry.detail != nil {
                Button(action: onToggleDetails) {
                    caption(isExpanded ? "Hide" : "Details", color: Palette.textAccent)
                }
                .buttonStyle(.plain)
            } else if let result = entry.result {
                caption(result, color: Palette.textAccent)
            }
        case .done, .running:
            if let result = entry.result {
                caption(result, color: Palette.textTertiary)
            }
        }
    }

    /// A Caption text on the right.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - color: Its colour.
    /// - Returns: The text.
    private func caption(_ text: String, color: Color) -> some View {
        Text(text)
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
    }
}
