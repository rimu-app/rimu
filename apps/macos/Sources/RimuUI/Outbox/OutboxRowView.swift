import RimuCore
import SwiftUI

/// A waiting message in the Outbox list, in the Figma "Message row" look
/// (6:78; read state): 76 high, radius 8, padding 10/12, three lines 2
/// apart. The top line "To: <first recipient>" (+N), a paperclip when it has
/// attachments, the account icon and the time it was queued; the subject; the
/// status line in its colour. Selected: bg/selected and the current row's
/// outline (`RowLook.outline`), drawn inside, which moves the content in by
/// its width as in Figma; with Increase Contrast every row has an outline.
struct OutboxRowView: View {
    /// The entry.
    let entry: OutboxEntry
    /// Names and attachments, once read.
    let summary: OutgoingSummary?
    /// Where it stands.
    let phase: OutboxPhase
    /// Whether it is selected.
    let isSelected: Bool
    /// The account's position for its icon, or `nil` to hide the icon (one account).
    let accountIndex: Int?
    /// The account's name, read by VoiceOver where the row shows the account's icon.
    var accountName: String?
    /// The row's outline (`RowLook.outline`), or `nil` for none.
    var outline: RowLook.Outline?

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The row.
    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.scaled(2)) {
            HStack(spacing: Metrics.scaled(6)) {
                Text(OutboxPresentation.senderLine(recipients: entry.recipients, people: summary?.people))
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Metrics.scaled(18))
                if let summary, !summary.attachments.isEmpty {
                    IconView(.paperclip, size: Metrics.scaled(12), color: Palette.textTertiary)
                        .accessibilityLabel("Has attachments")
                }
                if let accountIndex {
                    AccountIconView(index: accountIndex)
                        .scaleEffect(Metrics.factor)
                        .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
                }
                Text(MessageFormatting.listDate(entry.queuedAt == 0 ? nil : entry.queuedAt))
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .monospacedDigit()
                    .foregroundStyle(Palette.faintText(isSelected: isSelected))
                    .frame(height: Metrics.scaled(14))
            }
            .frame(height: Metrics.scaled(18))
            Text(entry.subject.isEmpty ? "(no subject)" : entry.subject)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            Text(OutboxPresentation.snippet(phase))
                .font(Typography.callout)
                .foregroundStyle(OutboxRowView.color(OutboxPresentation.tone(phase)))
                .lineLimit(1)
                .frame(height: Metrics.scaled(16))
        }
        .padding(.vertical, Metrics.scaled(10))
        .padding(.horizontal, Metrics.scaled(12))
        .padding(RowLook.inset(outline))
        .frame(maxWidth: .infinity, minHeight: Metrics.scaled(76) + 2 * RowLook.inset(outline), alignment: .topLeading)
        .background(isSelected ? Palette.selected : (hovering ? Palette.hover : Color.clear),
                    in: RoundedRectangle(cornerRadius: Metrics.scaled(8), style: .continuous))
        .rowOutline(outline, cornerRadius: Metrics.scaled(8))
        .clipShape(RoundedRectangle(cornerRadius: Metrics.scaled(8), style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // One element with one composed label.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            RowAccessibility.outboxLabel(
                for: entry, summary: summary, phase: phase, account: accountIndex == nil ? nil : accountName))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : [.isButton])
    }

    /// The colour of a status tone.
    ///
    /// - Parameter tone: The tone.
    /// - Returns: The colour.
    static func color(_ tone: OutboxTone) -> Color {
        switch tone {
        case .accent:
            return Palette.textAccent
        case .secondary:
            return Palette.textSecondary
        case .warning:
            return Palette.warning
        case .danger:
            return Palette.danger
        }
    }
}
