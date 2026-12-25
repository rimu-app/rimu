import SwiftUI

/// A question over the dimmed window before something is deleted (Figma
/// "Label, delete confirmation" 523:63154 and "Trash, Empty Trash
/// confirmation" 662:95545): a bg/overlay scrim over the whole window and a
/// 402 pt panel 330 from the top, centred (padding 20 inside a 1 pt
/// border/subtle, 8 apart, radius 12, bg/elevated, the Popover shadow): the
/// title (Headline, text/primary), the body (Callout, text/secondary), then
/// Cancel (Secondary) and the deleting button (a Primary button on
/// status/danger), right-aligned 8 apart, 10 below the body. Esc or a click
/// on the scrim cancels; Return does nothing, so it never deletes, and
/// neither button is the default.
struct ConfirmationDialog: View {
    /// The panel's width (Figma 402, its border included).
    static let width: CGFloat = 402
    /// The panel's distance from the window's top (Figma 330 in a 900 pt window).
    static let top: CGFloat = 330

    /// The question.
    let title: String
    /// What it takes with it; empty for no second line.
    let message: String
    /// The label of the button that deletes.
    let confirmTitle: String
    /// Called for Cancel and a click on the scrim.
    let cancel: @MainActor () -> Void
    /// Called for the button that deletes.
    let confirm: @MainActor () -> Void
    /// Called for Esc and Return; returns whether the key was taken.
    let handleKey: @MainActor (PaletteKey) -> Bool
    /// Esc and Return while the dialog is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()

    /// Scrim and panel.
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                Palette.overlay
                    .contentShape(Rectangle())
                    .onTapGesture { cancel() }
                    .accessibilityHidden(true)
                panel
                    .padding(.top, Self.panelTop(windowHeight: proxy.size.height))
            }
        }
        // Measured from the window's top edge, above the title bar's safe area.
        .ignoresSafeArea()
        .background(WindowReader { keys.window = $0 })
        .onAppear { keys.start(handler: handleKey) }
        .onDisappear { keys.stop() }
    }

    /// Where the panel's top goes: 330 from the window's top as in the
    /// design, higher in a window too short to show it whole there.
    ///
    /// - Parameter windowHeight: The window's height.
    /// - Returns: The distance from the top.
    static func panelTop(windowHeight: CGFloat) -> CGFloat {
        max(16, min(top, windowHeight / 2 - 120))
    }

    /// The panel.
    private var panel: some View {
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
                RimuButton(title: "Cancel", kind: .secondary) { cancel() }
                RimuButton(title: confirmTitle, kind: .primary, isDestructive: true) { confirm() }
            }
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
        .menuAccessibility(label: title, focusesCard: true)
    }
}
