import SwiftUI

/// The "Send status" strip of a waiting message (Figma 149:15372): radius 8,
/// padding 8/12, 10 apart; a 14 pt icon, the text (Callout, filling) and
/// the links (Body Medium, text/accent, 10 apart). Failed: status/danger-soft
/// with icon/alert in status/danger; offline: status/warning-soft with
/// icon/cloud-off in status/warning; queued or sending: bg/window with
/// icon/clock in text/secondary.
struct SendStatusStrip: View {
    /// What it shows.
    let state: SendStatusStripState
    /// Carries out a link.
    let onLink: (SendStatusLink) -> Void

    /// The strip.
    var body: some View {
        HStack(spacing: 10) {
            IconView(icon, size: Metrics.scaled(14), color: tint)
                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
            Text(state.text)
                .font(Typography.callout)
                .foregroundStyle(tint)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                ForEach(state.links, id: \.title) { link in
                    Button(link.title) { onLink(link) }
                        .buttonStyle(.plain)
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Palette.textAccent)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .frame(height: Metrics.scaled(34))
        .background(fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
