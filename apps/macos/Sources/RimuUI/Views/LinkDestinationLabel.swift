import AppKit
import SwiftUI

/// The link destination label (Figma 201:24158), at the bottom-left of the
/// reading pane while a link in a message is hovered or focused: bg/elevated,
/// a 1 pt border/subtle, radius 6, padding 4/8, a black 10 % shadow at y 2
/// with a 6 pt blur. The address without its scheme (Caption,
/// text/secondary), at most 480 wide and cut in the middle so the host and
/// the end of the path stay; when tracking parameters will be removed, the
/// cleaned address and "tracking removed" (Caption, text/tertiary, 6 after).
/// It takes no clicks.
struct LinkDestinationLabel: View {
    /// What the label says.
    let destination: LinkDestination

    /// The widest the address may be.
    static var maxTextWidth: CGFloat { Metrics.scaled(480) }

    /// The label.
    var body: some View {
        HStack(spacing: 6) {
            Text(Self.fitted(destination.text))
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .fixedSize()
            if destination.trackingRemoved {
                Text("tracking removed")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(height: Metrics.scaled(14))
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .shadow(color: .black.opacity(0.10), radius: 3, y: 2)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    /// The address shortened to `maxTextWidth` in the Caption style.
    ///
    /// - Parameter text: The address without its scheme.
    /// - Returns: The text to show.
    static func fitted(_ text: String) -> String {
        LinkDestinationText.truncate(text) { width(of: $0) <= maxTextWidth }
    }

    /// The width of a text in the Caption style (11 pt system font at the active text size, its tracking).
    ///
    /// - Parameter text: The text.
    /// - Returns: Its width in points.
    static func width(of text: String) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Typography.nsSystemFont(11), .kern: Typography.captionTracking,
        ]
        return ceil(NSAttributedString(string: text, attributes: attributes).size().width)
    }
}
