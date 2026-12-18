import AppKit
import SwiftUI

/// The file size menu of an attached image that the text does not show
/// (Figma "Image file size menu" in section 47): "Original" with the
/// file's size at the right and "Reduced" with the reduced copy's, a
/// check on the current one, which is also the line highlighted when the
/// menu opens; 224 wide, opening above the chip as in the frame. "Reduced" has no size while the copy is being
/// made, and cannot be chosen (and shows the file's own size) when
/// reducing would save nothing.
enum ImageFileSizeMenu {
    /// The menu's width.
    static let width: CGFloat = ImageSizeMenu.width
    /// The id of the "Original" line.
    static let originalID: String = "original"
    /// The id of the "Reduced" line.
    static let reducedID: String = "reduced"

    /// What the pop-up button reads.
    ///
    /// - Parameter reduction: The image's choice.
    /// - Returns: "Reduced" while the image is sent reduced, else "Original".
    static func label(_ reduction: ImageReductionChoice) -> String {
        reduction.isOn ? ImageReductionText.reduced : ImageReductionText.original
    }

    /// The menu's lines.
    ///
    /// - Parameter reduction: The image's choice.
    /// - Returns: "Original" and "Reduced".
    static func rows(_ reduction: ImageReductionChoice) -> [TextMenuRow] {
        [
            .choice(
                originalID, ImageReductionText.original,
                trailing: AttachmentFormatting.size(UInt64(reduction.originalBytes)), checked: !reduction.isOn),
            .choice(
                reducedID, ImageReductionText.reduced, trailing: ImageReductionText.reducedSize(reduction),
                checked: reduction.isOn, isEnabled: reduction.canChoose),
        ]
    }

    /// Open the menu for a pop-up button, or close it when it is open.
    ///
    /// - Parameters:
    ///   - opener: Identifies the button.
    ///   - anchor: The button's view.
    ///   - reduction: The image's choice.
    ///   - onChoose: Called with `true` for "Reduced", `false` for "Original".
    @MainActor
    static func toggle(
        opener: String, anchor: NSView, reduction: ImageReductionChoice, onChoose: @escaping @MainActor (Bool) -> Void
    ) {
        let menu: TextMenuPanel.Menu = TextMenuPanel.Menu(
            opener: opener, rows: rows(reduction), width: width, name: ImageReductionText.fileSize, opensAbove: true,
            onChoose: { id in
                if id == reducedID {
                    onChoose(true)
                } else if id == originalID {
                    onChoose(false)
                }
            })
        TextMenuPanel.shared.toggle(menu, highlighted: reduction.isOn ? reducedID : originalID, anchor: anchor)
    }
}

/// The pop-up button on the chip of an attached image that the text does
/// not show (Figma "File size pop-up button": the image size pop-up
/// button's component), reading "Original" or "Reduced"; it opens the
/// file size menu.
struct ImageFileSizePopUp: View {
    /// Identifies the button among the open menu's possible openers.
    let opener: String
    /// The image's choice.
    let reduction: ImageReductionChoice
    /// Called with `true` for "Reduced", `false` for "Original".
    let onChoose: @MainActor (Bool) -> Void

    /// The view the menu is placed at.
    @State private var anchor: MenuAnchor = MenuAnchor()

    /// The button.
    var body: some View {
        PopUpButton(
            title: ImageFileSizeMenu.label(reduction), dotIndex: nil, isOpen: TextMenuPanel.shared.opener == opener,
            accessibilityName: ImageReductionText.fileSize
        ) {
            guard let view = anchor.view else {
                return
            }
            ImageFileSizeMenu.toggle(opener: opener, anchor: view, reduction: reduction, onChoose: onChoose)
        }
        .fixedSize()
        .background(MenuAnchorReader(anchor: anchor, opener: opener))
    }
}
