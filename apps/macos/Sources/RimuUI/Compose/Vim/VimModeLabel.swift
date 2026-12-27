import SwiftUI

/// Vim mode's label beside the actions of an editor: the keys typed so far
/// (JetBrains Mono 11, text/secondary) and, 8 after them, the mode (Section,
/// text/tertiary). It gives way when the row is short of space.
struct VimModeLabel: View {
    /// The draft's Vim mode.
    let vim: VimState
    /// The space at its sides (none in Zen's footer).
    var padding: CGFloat = 8

    /// The keys and the mode, or nothing where they do not fit.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if !vim.pendingKeys.isEmpty {
                    Text(vim.pendingKeys)
                        .font(Self.keysFont)
                        .foregroundStyle(Palette.textSecondary)
                }
                Text(vim.mode.title)
                    .font(Typography.section)
                    .tracking(Typography.sectionTracking)
                    .foregroundStyle(Palette.textTertiary)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, padding)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(vim.mode.spokenTitle)
            .accessibilityValue(vim.pendingKeys)
            Color.clear
                .frame(width: 0, height: 0)
        }
        // After the error beside it, which has -2.
        .layoutPriority(-3)
    }

    /// JetBrains Mono 11, else the system's monospaced font.
    private static var keysFont: Font {
        let size: CGFloat = Typography.size(11)
        return Font(NSFont(name: "JetBrainsMono-Regular", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular))
    }
}
