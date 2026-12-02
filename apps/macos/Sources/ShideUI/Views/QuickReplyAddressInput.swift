import AppKit
import SwiftUI

/// The address input that replaces the recipients row's "+" (Figma 173:22424):
/// no border or fill, Body text, the accent caret, at least 120 wide; the
/// "Recipient suggestions" popover directly under it, left-aligned, 4 below.
/// Return or a comma make a chip (`QuickReplyModel.handleAddressKey`,
/// `ComposeModel.typeAddress`); Tab makes one and moves on to the body; Esc
/// or a click away closes it.
struct QuickReplyAddressInput: View {
    /// The quick reply.
    let quick: QuickReplyModel
    /// The field it types into.
    let field: AddressField
    /// The input's frame (global), where a click is not "away".
    @State private var inputFrame: CGRect = .zero
    /// The popover's frame (global).
    @State private var popoverFrame: CGRect = .zero
    /// Closes the input on a click away.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()
    /// Bumped to give the input the keyboard (on appearing and on request).
    @State private var focusToken: Int = 0

    /// The input's smallest width.
    static let minimumWidth: CGFloat = 120
    /// The input's text font (Body).
    static let font: NSFont = NSFont.systemFont(ofSize: 13)

    /// The input and its suggestions.
    var body: some View {
        let compose: ComposeModel = quick.compose
        TextField("", text: Binding(get: { compose.typing(in: field) }, set: { compose.typeAddress($0, in: field) }))
            .textFieldStyle(.plain)
            .font(Typography.body)
            .foregroundStyle(Palette.textPrimary)
            .tint(Palette.accent)
            .frame(width: Self.width(for: compose.typing(in: field)), height: 18)
            .background(TextFieldFocuser(token: focusToken))
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
                inputFrame = frame
                clicks.insideFrames = [frame, popoverFrame]
            }
            .overlay(alignment: .topLeading) {
                if compose.suggester.field == field, compose.suggester.isShowing {
                    RecipientSuggestionsView(suggester: compose.suggester) { index in
                        compose.suggester.highlight(index)
                        compose.acceptSuggestion()
                        quick.openAddressInput(field)
                    }
                    .fixedSize()
                    .offset(y: inputFrame.height + 4)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
                        popoverFrame = frame
                        clicks.insideFrames = [inputFrame, frame]
                    }
                }
            }
            .background(WindowReader { clicks.window = $0 })
            .onAppear {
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
