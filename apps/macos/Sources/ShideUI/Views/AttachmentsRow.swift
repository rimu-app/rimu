import ShideCore
import SwiftUI

/// The Figma "Attachments" row: chips 8 apart, each radius 8 on bg/surface
/// with a border/subtle outline, padding 8/12/8/10, a 28 pt type slot with a
/// 16 pt icon, the name (Body Medium) and "PDF · 184 KB" (Caption).
///
/// Display only: opening and saving attachments is not in the bridge yet.
struct AttachmentsRow: View {
    /// The attachments.
    let attachments: [AttachmentInfo]

    /// A horizontally scrolling row of chips.
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                    chip(attachment)
                }
            }
        }
    }

    /// One attachment chip.
    ///
    /// - Parameter attachment: The attachment.
    /// - Returns: The chip.
    private func chip(_ attachment: AttachmentInfo) -> some View {
        let name: String = attachment.filename.isEmpty ? "Untitled" : attachment.filename
        return HStack(spacing: 10) {
            IconView(AttachmentFormatting.icon(forMIME: attachment.mime))
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: 18)
                Text(AttachmentFormatting.meta(mime: attachment.mime, filename: attachment.filename, size: attachment.size))
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: 14)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 8)
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .help("\(name) · \(attachment.mime) · opening attachments is not built yet")
        .accessibilityElement(children: .combine)
    }
}
