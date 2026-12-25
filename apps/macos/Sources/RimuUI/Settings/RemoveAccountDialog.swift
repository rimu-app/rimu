import SwiftUI

/// The Remove account dialog (Figma 122:9299), drawn over the whole Settings
/// window: a bg/overlay scrim and a 380 pt panel 216 from the top (padding
/// 20/20/16/20, 8 apart, radius 12, bg/elevated, a 1 pt border/subtle, the
/// Popover shadow): "Remove <Account>?" (Headline), the body (Body,
/// text/secondary), then Cancel and Remove (Secondary, the label
/// status/danger), right-aligned 8 apart, 10 below the body. Esc cancels;
/// Return does not confirm, and neither button is the default. With open
/// drafts of the account the panel is the 402 pt `DialogPanel` (Figma
/// 680:98360): it names them under the text and offers to keep them in
/// another account, if there is one.
struct RemoveAccountDialog: View {
    /// The account's name.
    let name: String
    /// The open drafts and who may keep them.
    let request: RemovalRequest
    /// Closes the dialog without removing.
    let onCancel: () -> Void
    /// Removes the account; told whether its open drafts are kept in the other account.
    let onRemove: (_ keepsDrafts: Bool) -> Void

    /// Scrim and panel.
    var body: some View {
        ZStack(alignment: .top) {
            Palette.overlay
                .contentShape(Rectangle())
                .onTapGesture {}
            Group {
                if let drafts = request.draftsText {
                    DialogPanel(
                        title: RemoveAccountText.title(name: name), message: "\(RemoveAccountText.body)\n\n\(drafts)",
                        buttons: draftButtons)
                } else {
                    panel
                }
            }
            .padding(.top, 216)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAddTraits(.isModal)
    }

    /// Cancel, Keep Draft in the other account (if there is one) and Remove.
    private var draftButtons: [DialogButton] {
        var buttons: [DialogButton] = [DialogButton(title: "Cancel", shortcut: .cancelAction, action: onCancel)]
        if let keep = request.keepTitle {
            buttons.append(DialogButton(title: keep) { onRemove(true) })
        }
        buttons.append(DialogButton(title: "Remove", kind: .primary, isDestructive: true) { onRemove(false) })
        return buttons
    }

    /// The panel without open drafts.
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
                RimuButton(title: "Remove", kind: .secondary, isDestructive: true) { onRemove(false) }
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
