import SwiftUI

/// A button of a `DialogPanel`.
struct DialogButton: Identifiable {
    /// The label.
    let title: String
    /// The look: Primary for the action the dialog is about, else Secondary.
    var kind: RimuButton.Kind = .secondary
    /// Whether it deletes something (status/danger).
    var isDestructive: Bool = false
    /// The key that presses it, where the dialog has no `PaletteKeyMonitor`.
    var shortcut: KeyboardShortcut?
    /// Called for a click.
    let action: @MainActor () -> Void

    /// The label tells the buttons of a dialog apart.
    var id: String { title }
}

/// The panel of a question (Figma "Label, delete confirmation" 523:63154 and
/// the "Dialog" frames of board 680:98287): 402 wide (padding 20 inside a
/// 1 pt border/subtle, 8 apart, radius 12, bg/elevated, the Popover shadow):
/// the title (Headline, text/primary), the text (Callout, text/secondary),
/// then the buttons, right-aligned 8 apart, 10 below the text.
struct DialogPanel: View {
    /// The panel's width (Figma 402, its border included).
    static let width: CGFloat = 402

    /// The question.
    let title: String
    /// What it is about; empty for no second line.
    let message: String
    /// The buttons, left to right.
    let buttons: [DialogButton]

    /// The panel.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if !message.isEmpty {
                Text(message)
                    .font(Typography.callout)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ForEach(buttons) { button in
                    RimuButton(
                        title: button.title, kind: button.kind, isDestructive: button.isDestructive, action: button.action)
                        .keyboardShortcut(button.shortcut)
                }
            }
            .lineLimit(1)
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 20 inside the 1 pt border, which Figma counts in the size.
        .padding(21)
        .frame(width: Metrics.scaled(Self.width), alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
    }
}
