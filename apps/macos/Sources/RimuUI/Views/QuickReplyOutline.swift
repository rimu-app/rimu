import SwiftUI

/// The open quick reply's card behind its rows: radius 10, bg/surface.
/// Normally (Figma "Quick reply", State=Focused) a 1 pt accent/default
/// border and a 3 pt accent ring at 22%. After a Send held back by the
/// missing attachment warning (Figma 530:67280, dark 530:68202) the border
/// is 2 pt status/warning for as long as the refusal lasts, and, unless
/// Reduce Motion was on, the box glows once: a status/warning drop shadow
/// (blur 14, spread 3, full opacity at its peak) around the card, which
/// comes in over 0.15 s, holds 0.25 s and fades over 0.6 s. The glow is
/// drawn outside the card, behind it, by `QuickReplyGlow`, and reaches
/// `glowReach` beyond its edges; nothing around the quick reply clips it (the reading pane's
/// sides and bottom leave 24 or more).
struct QuickReplyOutline: ViewModifier {
    /// How far the glow reaches beyond the card: the spread, the blur,
    /// and 3 more so its faint tail (under 1%) ends without an edge.
    static let glowReach: CGFloat = 3 + 14 + 3
    /// The card's corner radius.
    static let radius: CGFloat = 10

    /// The draft's warning.
    let warning: AttachmentWarning
    /// The glow's strength, 0 (none) to 1 (its peak).
    @State private var glow: Double = 0
    /// The running fade, cancelled when another glow starts.
    @State private var fade: Task<Void, Never>?

    /// The content over the card.
    ///
    /// - Parameter content: The box's rows.
    /// - Returns: The rows with the card, its border and the ring or glow behind them.
    func body(content: Content) -> some View {
        let refused: Bool = warning.isRefused
        return content
            .background(
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .fill(Palette.surface)
                    .strokeBorder(refused ? Palette.warning : Palette.accent, lineWidth: refused ? 2 : 1)
            )
            .background {
                if refused {
                    QuickReplyGlow(color: Palette.warning, radius: Self.radius, reach: Self.glowReach)
                        .padding(-Self.glowReach)
                        .opacity(glow)
                        .allowsHitTesting(false)
                } else {
                    RoundedRectangle(cornerRadius: Self.radius + 3, style: .continuous)
                        .fill(Palette.accent.opacity(0.22))
                        .padding(-3)
                }
            }
            .onChange(of: warning.effects) { _, _ in
                pulse()
            }
            .onChange(of: refused) { _, isRefused in
                if !isRefused {
                    fade?.cancel()
                    glow = 0
                }
            }
            .onAppear {
                // A snapshot run shows the glow at its peak.
                if refused, AttachmentWarningSnapshotSample.holdsGlow {
                    glow = 1
                }
            }
    }

    /// Glow once: in, hold, out (held at its peak in a snapshot run).
    private func pulse() {
        fade?.cancel()
        withAnimation(.easeOut(duration: 0.15)) {
            glow = 1
        }
        guard !AttachmentWarningSnapshotSample.holdsGlow else {
            return
        }
        fade = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else {
                return
            }
            withAnimation(.easeIn(duration: 0.6)) {
                glow = 0
            }
        }
    }
}
