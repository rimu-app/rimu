import SwiftUI

/// The missing attachment line (Figma 530:66575, 530:67946): "You wrote
/// “attached”, but no file is attached." in Caption, status/warning. In the
/// compose window's bottom bar it sits where "Saved 09:51" does; in the
/// quick reply where "Signature added on send" does. After a Send held
/// back with Reduce Motion on it gets an amber background instead of the
/// shake or the glow: status/warning-soft, radius 5, padding 4/8, the
/// background starting where the line's slot starts.
struct AttachmentWarningLine: View {
    /// The line.
    let text: String
    /// Whether it has the amber background.
    let highlighted: Bool
    /// The space between the slot's start and the text when not highlighted
    /// (6 in the bottom bar, 8 in the quick reply).
    let inset: CGFloat

    /// The line, highlighted or not.
    var body: some View {
        Text(text)
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(Palette.warning)
            .lineLimit(1)
            .padding(.vertical, highlighted ? 4 : 0)
            .padding(.horizontal, highlighted ? 8 : 0)
            .background(
                highlighted ? Palette.warningSoft : Color.clear,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .padding(.leading, highlighted ? 0 : inset)
            .fixedSize(horizontal: false, vertical: true)
    }
}
