import SwiftUI

/// The light paper card under a light-only HTML body in the dark appearance
/// (Figma "HTML paper"): a white rounded background (radius 8, no border,
/// no shadow), the body inset 20 above and below and 24 at the sides, and the
/// whole card with its content dimmed to 90% brightness by a black overlay
/// at 10% that takes no clicks. The body is inset, not clipped: a clip shape
/// over the web view breaks its snapshot. Off, the content is shown as is.
struct BodyPaperCard<Content: View>: View {
    /// Whether the card is shown.
    let isOn: Bool
    /// The body.
    @ViewBuilder let content: () -> Content

    /// The content, on the card when `isOn`.
    var body: some View {
        if isOn {
            content()
                .padding(.vertical, BodyPaper.verticalPadding)
                .padding(.horizontal, BodyPaper.horizontalPadding)
                .background(
                    RoundedRectangle(cornerRadius: BodyPaper.cornerRadius, style: .continuous)
                        .fill(Color.white)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: BodyPaper.cornerRadius, style: .continuous)
                        .fill(Color.black.opacity(BodyPaper.dimming))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                )
        } else {
            content()
        }
    }
}
