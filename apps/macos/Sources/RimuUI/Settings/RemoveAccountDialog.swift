import SwiftUI

/// The Remove account dialog (Figma 122:9299), drawn over the whole Settings
/// window: a bg/overlay scrim and a 380 pt panel 216 from the top (padding
/// 20/20/16/20, 8 apart, radius 12, bg/elevated, a 1 pt border/subtle, the
/// Popover shadow): "Remove <Account>?" (Headline), the body (Body,
/// text/secondary), then Cancel and Remove (Secondary, the label
/// status/danger), right-aligned 8 apart, 10 below the body. Esc cancels;
/// Return does not confirm, and neither button is the default.
struct RemoveAccountDialog: View {
    /// The account's name.
    let name: String
    /// Closes the dialog without removing.
    let onCancel: () -> Void
    /// Removes the account.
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
            Text(RemoveAccountText.title(name: name))
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            Text(RemoveAccountText.body)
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
