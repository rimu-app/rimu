import SwiftUI

/// The original of a reply or forward at the bottom of the Zen column. Closed
/// (Figma 731:704) it is a line: a 12 pt chevron-right and, 6 after it, the
/// card's caption (Caption, text/tertiary); a click opens it. Open (731:718)
/// it is the full editor's card, whose top row closes it. For an encrypted
/// original that was left out (731:729) the line has a lock, "Encrypted ·
/// original left out" and, at the right end, "Include unencrypted" (Caption,
/// text/accent).
struct ZenOriginalView: View {
    /// The draft.
    let model: ComposeModel
    /// What to show.
    let original: ZenOriginal
    /// Whether a light-only original is darkened in a dark colour set.
    let darkensLightEmails: Bool
    /// The most height the card may take.
    let maxHeight: CGFloat

    /// The line or the card.
    var body: some View {
        switch original {
        case .closed(let caption):
            Button {
                model.isZenOriginalOpen = true
            } label: {
                HStack(spacing: 6) {
                    icon(.chevronRight)
                    text(caption)
                }
                .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .frame(height: Metrics.scaled(14))
            .accessibilityLabel(caption)
            .accessibilityValue("Collapsed")
        case .open:
            ComposeForwardedOriginal(
                model: model, darkensLightEmails: darkensLightEmails, maxHeight: maxHeight,
                onClose: { model.isZenOriginalOpen = false })
        case .leftOut:
            HStack(spacing: 6) {
                icon(.lock)
                    .accessibilityHidden(true)
                text(EncryptedOriginalText.leftOut)
                Spacer(minLength: 0)
                Button(EncryptedOriginalText.include) {
                    Task { await model.includeEncryptedOriginal() }
                }
                .buttonStyle(.plain)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textAccent)
                .fixedSize()
            }
            .frame(height: Metrics.scaled(14))
            .accessibilityElement(children: .contain)
        }
    }

    /// The line's 12 pt icon.
    ///
    /// - Parameter icon: The icon.
    /// - Returns: The icon in text/tertiary.
    private func icon(_ icon: Icon) -> some View {
        IconView(icon, size: Metrics.scaled(12), color: Palette.textTertiary)
            .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
    }

    /// The line's text.
    ///
    /// - Parameter words: The words.
    /// - Returns: One line in Caption, text/tertiary.
    private func text(_ words: String) -> some View {
        Text(words)
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(Palette.textTertiary)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}
