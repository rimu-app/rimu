import AppKit
import SwiftUI

/// A message's "Add signature" checkbox (Figma "Signature checkbox" in
/// "Quick reply, signature checkbox on" 570:71897 and in "Compose, forward
/// with signature checkbox in the bottom bar on, signature shown"
/// 570:72160): the Settings checkbox (`RimuCheckbox`: a 16 pt box, 8 before
/// the Body title) in the quick reply's actions row and the compose
/// window's bottom bar, 8 after the trash button's own 4 pt gap. Assistive
/// apps get a checkbox named "Add signature" with its value, and it takes
/// the keyboard as the buttons beside it do.
struct SignatureCheckbox: View {
    /// Whether the message is sent with the signature.
    let isOn: Bool
    /// Ticks or unticks it.
    let onChange: (Bool) -> Void

    /// The checkbox with its 8 pt left inset.
    var body: some View {
        RimuCheckbox(SignatureText.addToMessage, isOn: Binding(get: { isOn }, set: { onChange($0) }))
            .padding(.leading, 8)
            // In a narrow box the title is cut short before the buttons give way.
            .layoutPriority(-1)
    }
}

/// The signature under a forward's "Forwarded original" card (Figma
/// "Signature" 571:72136): the sending account's signature as the core will
/// add it after the original when the message is sent, read-only, in the
/// editor's text style and at the editor text's left edge, 12 under the
/// card. It shows while "Add signature" is ticked
/// (`ComposeModel.signatureAfterOriginal`). At most `maxLines` lines show.
struct ComposeSignatureText: View {
    /// The most lines shown; a longer signature is cut with an ellipsis here (not in the message).
    static let maxLines: Int = 8

    /// The signature in Markdown, as the account holds it.
    let text: String

    /// The height the text takes for a signature.
    ///
    /// - Parameter text: The signature; `nil` when none shows.
    /// - Returns: One editor line per line of the signature, up to `maxLines`; 0 for none.
    static func height(of text: String?) -> CGFloat {
        guard let text else {
            return 0
        }
        let lines: Int = text.split(separator: "\n", omittingEmptySubsequences: false).count
        return CGFloat(min(max(lines, 1), maxLines)) * Typography.messageEditorLineHeight
    }

    /// The signature's lines.
    var body: some View {
        Text(verbatim: text)
            .font(Font(Typography.messageEditorFont()))
            .lineSpacing(Self.extraLineHeight)
            .foregroundStyle(Palette.textPrimary)
            .lineLimit(Self.maxLines)
            .truncationMode(.tail)
            .padding(.top, Self.extraLineHeight / 2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: Self.height(of: text), alignment: .topLeading)
            .accessibilityLabel("Signature: \(text)")
    }

    /// What the editor's fixed line height adds to the font's own: the
    /// space between lines, half of it above the first.
    private static var extraLineHeight: CGFloat {
        let font: NSFont = Typography.messageEditorFont()
        return max(0, Typography.messageEditorLineHeight - ceil(font.ascender - font.descender + font.leading))
    }
}
