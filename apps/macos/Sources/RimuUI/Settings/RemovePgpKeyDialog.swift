import SwiftUI

/// The words of the Remove PGP key dialog.
public enum RemovePgpKeyText {
    /// The dialog's title.
    public static let title: String = "Remove PGP key?"
    /// The dialog's body.
    public static let body: String = "Mail encrypted to it can no longer be opened on this Mac."
}

/// The Remove PGP key dialog (Figma "Settings · Remove PGP key"), drawn
/// over the whole Settings window as Remove account is: a bg/overlay scrim
/// and a 380 pt panel 216 from the top (padding 20/20/16/20, 8 apart,
/// radius 12, bg/elevated, a 1 pt border/subtle, the Popover shadow):
/// "Remove PGP key?" (Headline), the body (Body, text/secondary), then
/// Cancel and Remove (Secondary, the label status/danger), right-aligned 8
/// apart, 10 below the body. Esc cancels; Return does not confirm, and
/// neither button is the default.
struct RemovePgpKeyDialog: View {
    /// Closes the dialog without removing.
    let onCancel: () -> Void
    /// Removes the key.
    let onRemove: () -> Void

    /// Scrim and panel.
    var body: some View {
        ZStack(alignment: .top) {
            Palette.overlay
                .contentShape(Rectangle())
                .onTapGesture {}
            panel
                .padding(.top, 216)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAddTraits(.isModal)
    }

    /// The panel.
    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(RemovePgpKeyText.title)
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            Text(RemovePgpKeyText.body)
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                RimuButton(title: "Cancel", kind: .secondary, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                RimuButton(title: "Remove", kind: .secondary, isDestructive: true, action: onRemove)
            }
            .padding(.top, 10)
        }
        .padding(.top, 20)
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .frame(width: Metrics.scaled(380), alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .popoverShadow()
    }
}
