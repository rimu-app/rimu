import SwiftUI

/// The "Send status" strip of a waiting message (Figma 149:15372): an icon,
/// what the message waits for or why it failed, and what can be done about it.
///
/// Its colours and icon tell a failed message, one that waits for the
/// connection and one that is queued, sending or scheduled apart; the text
/// says the same in words. The text is cut at its end where it is too long.
/// The links never are: where they would leave the text too little of the
/// line, they go on a line below it.
struct SendStatusStrip: View {
    /// What it shows.
    let state: SendStatusStripState
    /// Carries out a link.
    let onLink: (SendStatusLink) -> Void

    /// The strip: the links beside the text while it keeps a readable part
    /// of the line, else on a line of their own under it.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                mark
                text
                links
            }
            HStack(alignment: .top, spacing: 10) {
                mark
                VStack(alignment: .leading, spacing: 6) {
                    text
                    links
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .frame(minHeight: Metrics.scaled(34))
        .background(fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The icon, on the text's line.
    private var mark: some View {
        IconView(icon, size: Metrics.scaled(14), color: tint)
            .frame(width: Metrics.scaled(14), height: Metrics.scaled(18))
    }

    /// The text on one line, truncated at its end.
    private var text: some View {
        Text(state.text)
            .font(Typography.callout)
            .foregroundStyle(tint)
            .lineLimit(1)
            .frame(minWidth: 0, idealWidth: Metrics.scaled(200), maxWidth: .infinity, alignment: .leading)
            .frame(height: Metrics.scaled(18))
    }

    /// The links, with their whole titles.
    private var links: some View {
        HStack(spacing: 10) {
            ForEach(state.links, id: \.title) { link in
                Button(link.title) { onLink(link) }
                    .buttonStyle(.plain)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textAccent)
                    .fixedSize()
            }
        }
        .frame(height: Metrics.scaled(18))
    }

    /// The icon.
    private var icon: Icon {
        switch state.kind {
        case .failed:
            return .alert
        case .offline:
            return .cloudOff
        case .pending, .scheduled:
            return .clock
        }
    }

    /// The icon and text colour.
    private var tint: Color {
        switch state.kind {
        case .failed:
            return Palette.danger
        case .offline:
            return Palette.warning
        case .pending:
            return Palette.textSecondary
        case .scheduled:
            return Palette.textTertiary
        }
    }

    /// The fill.
    private var fill: Color {
        switch state.kind {
        case .failed:
            return Palette.dangerSoft
        case .offline:
            return Palette.warningSoft
        case .pending, .scheduled:
            return Palette.window
        }
    }
}
