import SwiftUI

/// The mark of a draft that will be signed (Figma "48 · Signing outgoing
/// mail", "Signed mark"): `icon/seal-check` with its lines in
/// text/tertiary, after the From address and its chevron. 14 pt in the
/// compose window, 16 pt in the quick reply. It only tells; signing is
/// chosen per account in Settings › Accounts.
struct SignedMark: View {
    /// The icon's edge, before text scaling.
    let size: CGFloat

    /// The icon, named "Signed" for VoiceOver and as a tooltip.
    var body: some View {
        IconView(.sealCheck, size: Metrics.scaled(size), color: Palette.textTertiary)
            .accessibilityLabel(OutgoingSigningText.signed)
            .help(OutgoingSigningText.signed)
    }
}
