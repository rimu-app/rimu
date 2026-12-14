import RimuCore
import SwiftUI

/// A saved local draft in the Drafts list, laid out like a message row:
/// recipients and "Draft · Saved 09:51" on top, the subject, then the preview.
/// Marked as local (not on the server yet). Clicking reopens its compose window.
struct DraftRowView: View {
    /// The draft.
    let draft: DraftEntry
    /// Reopens it.
    let onOpen: () -> Void
    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The three lines.
    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: Metrics.scaled(2)) {
                HStack(spacing: Metrics.scaled(6)) {
                    IconView(.draft, size: Metrics.scaled(12), color: Palette.textTertiary)
                    Text(draft.to.isEmpty ? "No recipients" : draft.to.joined(separator: ", "))
                        .font(Typography.body)
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                        .frame(height: Metrics.scaled(18))
                    Spacer(minLength: Metrics.scaled(6))
                    Text("On this Mac · \(MessageFormatting.listDate(draft.updatedAt))")
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                }
                Text(draft.subject.isEmpty ? "(no subject)" : draft.subject)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(18))
                Text(draft.preview)
                    .font(Typography.callout)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(16))
            }
            .padding(.vertical, Metrics.scaled(10))
            .padding(.horizontal, Metrics.scaled(12))
            .frame(maxWidth: .infinity, minHeight: Metrics.scaled(76), alignment: .topLeading)
            .background(hovering ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: Metrics.scaled(8), style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Saved on this Mac only, not yet in your account's Drafts")
    }
}
