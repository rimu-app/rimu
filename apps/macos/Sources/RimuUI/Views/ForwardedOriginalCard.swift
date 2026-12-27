import SwiftUI

/// The "Forwarded original" card (Figma "HTML paper" 173:22851 in the
/// Outbox, "Forwarded original" 277:37642 light and 277:37706 dark in the
/// compose window): radius 8, padding 20 above and below and 24 at the
/// sides, rows 10 apart. The first row is the caption "Forwarded message ·
/// <sender> · <date>" (Caption, text/tertiary, one line, truncating, filling
/// the width) and, when `onRemove` is set, a "Remove" text link 8 after it
/// (Caption, text/accent); the original follows. With `onClose` set (Zen,
/// Figma 731:718) a 12 pt chevron-down stands 6 before the caption, and a
/// click on either closes the card. On paper the card is the
/// `BodyPaperCard` and the caption and link use Arctic's light colours, as
/// the content does; `.bordered` is bg/surface with a 1 pt inside
/// border/subtle stroke; `.plain` draws the rows without a card.
struct ForwardedOriginalCard<Content: View>: View {
    /// The caption.
    let caption: String
    /// How the card is drawn.
    let style: ForwardedOriginalStyle
    /// Removes the original; `nil` shows no "Remove" link (the Outbox).
    var onRemove: (@MainActor () -> Void)?
    /// Closes the card to a line; `nil` for a card that is always open.
    var onClose: (@MainActor () -> Void)?
    /// The rendered original.
    @ViewBuilder let content: () -> Content

    /// The rows, on the card the style asks for.
    var body: some View {
        switch style {
        case .paper:
            BodyPaperCard(isOn: true) {
                rows
            }
        case .bordered:
            rows
                .padding(.vertical, BodyPaper.verticalPadding)
                .padding(.horizontal, BodyPaper.horizontalPadding)
                .background(RoundedRectangle(cornerRadius: BodyPaper.cornerRadius, style: .continuous).fill(Palette.surface))
                .overlay(
                    RoundedRectangle(cornerRadius: BodyPaper.cornerRadius, style: .continuous)
                        .strokeBorder(Palette.borderSubtle, lineWidth: 1)
                        .allowsHitTesting(false)
                )
        case .plain:
            rows
        }
    }

    /// The header row and the original, 10 apart.
    private var rows: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                if let onClose {
                    Button(action: onClose) {
                        HStack(spacing: 6) {
                            IconView(.chevronDown, size: Metrics.scaled(12), color: color(.textTertiary))
                                .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
                            captionText
                        }
                        .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(caption)
                    .accessibilityValue("Expanded")
                } else {
                    captionText
                }
                if let onRemove {
                    Button(ForwardedCaption.removeTitle) { onRemove() }
                        .buttonStyle(.plain)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(color(.textAccent))
                        .fixedSize()
                }
            }
            .frame(height: Metrics.scaled(14))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The caption, filling the width.
    private var captionText: some View {
        Text(caption)
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(color(.textTertiary))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A Palette colour as the card shows it: Arctic's light one on paper
    /// (the paper's content is drawn light whatever the theme), else the
    /// active theme's.
    ///
    /// - Parameter paletteColor: The colour.
    /// - Returns: The colour to draw with.
    private func color(_ paletteColor: PaletteColor) -> Color {
        switch style {
        case .paper:
            return ActiveTheme.color(in: BuiltInThemes.arctic.light, paletteColor.token)
        case .bordered, .plain:
            return Palette.color(paletteColor)
        }
    }
}
