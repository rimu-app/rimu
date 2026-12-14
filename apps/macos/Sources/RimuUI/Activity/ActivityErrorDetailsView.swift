import AppKit
import SwiftUI

/// The block under an open error row (Figma "Error details"): left padding
/// 118 so it lines up with the row text, top 2, right 12, bottom 10; a box of
/// bg/inset, radius 8, padding 10/12, 8 apart: the account and host, then
/// the raw message (Mono 12.5/20, text/secondary, wrapping), then the "Fix"
/// (only for errors the user can fix) and "Copy details" links (Body Medium,
/// text/accent, 16 apart).
struct ActivityErrorDetailsView: View {
    /// The error entry.
    let entry: ActivityEntry
    /// Starts the sign-in fix.
    let onFix: () -> Void
    /// Copies the details.
    let onCopy: () -> Void

    /// The block.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ActivityFormat.detailText(entry))
                .font(Font(Self.monoFont))
                .lineSpacing(Self.monoLineSpacing)
                // Half the extra leading above the first and below the last line, as Figma sets a 20 pt line.
                .padding(.vertical, Self.monoLineSpacing / 2)
                .foregroundStyle(Palette.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 16) {
                if entry.detail?.fixable == true {
                    link("Fix", action: onFix)
                }
                link("Copy details", action: onCopy)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.top, 2)
        .padding(.trailing, 12)
        .padding(.bottom, 10)
        .padding(.leading, 118)
    }

    /// The Figma Mono style: JetBrains Mono 12.5 when installed, at the text size.
    @MainActor private static var monoFont: NSFont { Typography.markdownEditorFont() }

    /// Extra space between lines for the 20 pt line height (at the text size).
    @MainActor private static var monoLineSpacing: CGFloat {
        let font: NSFont = monoFont
        let natural: CGFloat = font.ascender - font.descender + font.leading
        return max(0, Metrics.scaled(20) - natural)
    }

    /// A text link.
    ///
    /// - Parameters:
    ///   - title: The link text.
    ///   - action: What it does.
    /// - Returns: The link.
    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Typography.bodyMedium)
                .foregroundStyle(Palette.textAccent)
                .frame(height: Metrics.scaled(18))
        }
        .buttonStyle(.plain)
    }
}
