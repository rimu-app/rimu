import SwiftUI

/// What an image chip in the text shows; two chips that show the same are
/// as wide as each other.
struct ImageTokenContent: Hashable {
    /// The reference with the file's name: `![Hours](hours.png){width=240}`.
    let title: String
    /// The line under it: "PNG · 186 KB · sent inline".
    let detail: String
    /// The size pop-up's label.
    let size: String
}

/// An inline image in the message text (Figma "Inline image token"): on
/// bg/inset with radius 6, padding 6/10/6/6, 10 apart: a 60 by 28 picture
/// of the image, the reference in Mono and a Caption line about the file,
/// both text/tertiary, and the image size pop-up button; 47 high. The
/// line about the file gives the size that is sent: the reduced copy's
/// for an image set to "Reduce file size" (Figma section 47).
struct InlineImageTokenChip: View {
    /// The chip's height.
    static var height: CGFloat { Metrics.scaled(47) }

    /// The image.
    let token: InlineImageToken
    /// The texts.
    let content: ImageTokenContent
    /// Identifies the pop-up among the menu's openers.
    let opener: String
    /// The width written for the image, or `nil` for none (Original).
    let current: InlineImageWidth?
    /// Called with the width chosen in the menu (`nil` for Original).
    let onChoose: @MainActor (InlineImageWidth?) -> Void
    /// Called when "Reduce file size" is chosen in the menu.
    let onToggleReduction: @MainActor () -> Void

    /// The chip.
    var body: some View {
        HStack(spacing: 10) {
            thumbnail
            VStack(alignment: .leading, spacing: 1) {
                Text(content.title)
                    .font(Font(Typography.markdownEditorFont()))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(height: Metrics.scaled(20))
                Text(content.detail)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(14))
            }
            .foregroundStyle(Palette.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            ImageSizePopUp(
                opener: opener, current: current, original: token.pixelWidth, reduction: token.reduction, onChoose: onChoose,
                onToggleReduction: onToggleReduction)
        }
        .padding(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 10))
        .frame(height: Self.height)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Image \(token.filename)")
    }

    /// The picture of the image, filling 60 by 28.
    private var thumbnail: some View {
        ZStack {
            if let image = token.thumbnail {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: Metrics.scaled(60), height: Metrics.scaled(28))
        .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 1.5, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}
