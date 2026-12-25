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
    /// The panel's distance from the window's top (Figma 330 in a 900 pt window).
    static let top: CGFloat = 330

    /// The question.
    let title: String
    /// Lines shown before the message, if any (`DialogPanel.preview`).
    let preview: String?
    /// What it takes with it; empty for no second line.
    let message: String
    /// The buttons, left to right.
    let buttons: [DialogButton]
    /// Called for a click on the scrim.
    let cancel: @MainActor () -> Void
    /// Called for Esc and Return; returns whether the key was taken.
    let handleKey: @MainActor (PaletteKey) -> Bool
    /// Esc and Return while the dialog is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()

    /// A question with any buttons.
    ///
    /// - Parameters:
    ///   - title: The question.
    ///   - preview: Lines shown before the message, if any.
    ///   - message: What it is about; empty for no second line.
    ///   - buttons: The buttons, left to right.
    ///   - cancel: Called for a click on the scrim.
    ///   - handleKey: Called for Esc and Return; returns whether the key was taken.
    init(
        title: String, preview: String? = nil, message: String, buttons: [DialogButton], cancel: @escaping @MainActor () -> Void,
        handleKey: @escaping @MainActor (PaletteKey) -> Bool
    ) {
        self.title = title
        self.preview = preview
        self.message = message
        self.buttons = buttons
        self.cancel = cancel
        self.handleKey = handleKey
    }

    /// A question before something is deleted: Cancel and the button that deletes.
    ///
    /// - Parameters:
    ///   - title: The question.
    ///   - message: What it takes with it; empty for no second line.
    ///   - confirmTitle: The label of the button that deletes.
    ///   - cancel: Called for Cancel and a click on the scrim.
    ///   - confirm: Called for the button that deletes.
    ///   - handleKey: Called for Esc and Return; returns whether the key was taken.
    init(
        title: String, message: String, confirmTitle: String, cancel: @escaping @MainActor () -> Void,
        confirm: @escaping @MainActor () -> Void, handleKey: @escaping @MainActor (PaletteKey) -> Bool
    ) {
        self.init(
            title: title, message: message,
            buttons: [
                DialogButton(title: "Cancel", action: cancel),
                DialogButton(title: confirmTitle, kind: .primary, isDestructive: true, action: confirm),
            ],
            cancel: cancel, handleKey: handleKey)
    }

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
        DialogPanel(title: title, preview: preview, message: message, buttons: buttons)
            .menuAccessibility(label: title, focusesCard: true)
    }
}
