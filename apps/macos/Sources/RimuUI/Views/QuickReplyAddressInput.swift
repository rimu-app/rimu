import AppKit
import SwiftUI

/// The address input that replaces the recipients row's "+" (Figma 173:22424):
/// no border or fill, Body text, the accent caret, at least 120 wide; the
/// "Recipient suggestions" popover directly under it, left-aligned, 4 below
/// (in a child window, so the reading pane does not cut it off; a click in
/// it is not a click away).
/// Return or a comma make a chip (`QuickReplyModel.handleAddressKey`,
/// `ComposeModel.typeAddress`); Tab makes one and moves on to the body; a
/// click away closes it; Esc closes the suggestions, else the whole box.
struct QuickReplyAddressInput: View {
    /// The quick reply.
    let quick: QuickReplyModel
    /// The field it types into.
    let field: AddressField
    /// Closes the input on a click away.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()
    /// Bumped to give the input the keyboard (on appearing and on request).
    @State private var focusToken: Int = 0

    /// The input's smallest width at the active text size (120 at Default).
    static var minimumWidth: CGFloat { Metrics.scaled(120) }
    /// The input's text font (Body, at the active text size).
    static var font: NSFont { Typography.nsSystemFont(13) }

    /// The input and its suggestions.
    var body: some View {
        let compose: ComposeModel = quick.compose
        TextField("", text: Binding(get: { compose.typing(in: field) }, set: { compose.typeAddress($0, in: field) }))
            .textFieldStyle(.plain)
            .font(Typography.body)
            .foregroundStyle(Palette.textPrimary)
            .tint(Palette.accent)
            .frame(width: Self.width(for: compose.typing(in: field)), height: Metrics.scaled(18))
            .background(TextFieldFocuser(token: focusToken))
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
                clicks.insideFrames = [frame]
            }
            .background(
                RecipientSuggestionsAnchor(
                    suggester: compose.suggester,
                    isShowing: compose.suggester.field == field && compose.suggester.isShowing,
                    rowCount: compose.suggester.suggestions.count
                ) { index in
                    compose.suggester.highlight(index)
                    compose.acceptSuggestion()
                    quick.openAddressInput(field)
                }
            )
            .background(WindowReader { clicks.window = $0 })
            .onAppear {
                // A click on a recipient selects it and keeps the keyboard here.
                clicks.ignores = RecipientMouseView.isHit(by:)
                clicks.start { [quick] in quick.closeAddressInput() }
                focusToken += 1
            }
            .onChange(of: quick.addressFocusRequests) { focusToken += 1 }
            .onDisappear { clicks.stop() }
            .accessibilityLabel("Add a recipient")
    }

    /// The input's width for its text: the text's width, at least 120.
    ///
    /// - Parameter text: The text typed.
    /// - Returns: The width in points.
    static func width(for text: String) -> CGFloat {
        let measured: CGFloat = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4
        return max(minimumWidth, measured)
    }
}
