import AppKit
import SwiftUI

/// The image size menu of an inline image (Figma "Image size menu"
/// 590:76377): Small, Medium, Large, Best fit and Original, each but Best
/// fit with its width at the right, a check on the current size, which is also the line
/// highlighted when the menu opens; 200 wide. A width typed by hand that is
/// none of the menu's checks nothing.
enum ImageSizeMenu {
    /// The menu's width.
    static let width: CGFloat = 200
    /// What VoiceOver names the menu and its pop-up button.
    static let name: String = "Image size"

    /// The menu's lines.
    ///
    /// - Parameters:
    ///   - current: The width written for the image, or `nil` for none (Original).
    ///   - original: The image's own width in pixels.
    /// - Returns: One line per size.
    static func rows(current: InlineImageWidth?, original: Int) -> [TextMenuRow] {
        InlineImageSize.allCases.map { size in
            TextMenuRow.choice(
                size.rawValue, size.title, trailing: size.caption(original: original), checked: size.width == current)
        }
    }

    /// Open the menu for a pop-up button, or close it when it is open.
    ///
    /// - Parameters:
    ///   - opener: Identifies the button.
    ///   - anchor: The button's view.
    ///   - current: The width written for the image, or `nil` for none.
    ///   - original: The image's own width in pixels.
    ///   - onChoose: Called with the chosen width (`nil` for Original).
    @MainActor
    static func toggle(
        opener: String, anchor: NSView, current: InlineImageWidth?, original: Int,
        onChoose: @escaping @MainActor (InlineImageWidth?) -> Void
    ) {
        let menu: TextMenuPanel.Menu = TextMenuPanel.Menu(
            opener: opener, rows: rows(current: current, original: original), width: width, name: name,
            onChoose: { id in
                if let size = InlineImageSize(rawValue: id) {
                    onChoose(size.width)
                }
            })
        TextMenuPanel.shared.toggle(menu, highlighted: InlineImageSize.size(width: current)?.rawValue, anchor: anchor)
    }
}

/// The pop-up button that shows an inline image's size and opens the image
/// size menu (Figma "Image size pop-up button": the Settings pop-up
/// button), 30 high, on an attachment chip and on the image's chip in the
/// message text.
struct ImageSizePopUp: View {
    /// Identifies the button among the open menu's possible openers.
    let opener: String
    /// The width written for the image, or `nil` for none (Original).
    let current: InlineImageWidth?
    /// The image's own width in pixels.
    let original: Int
    /// The button's height.
    var height: CGFloat = Metrics.scaled(30)
    /// Called with the chosen width (`nil` for Original).
    let onChoose: @MainActor (InlineImageWidth?) -> Void

    /// The view the menu is placed at.
    @State private var anchor: MenuAnchor = MenuAnchor()

    /// The button.
    var body: some View {
        PopUpButton(
            title: InlineImageSize.label(width: current), dotIndex: nil, isOpen: TextMenuPanel.shared.opener == opener,
            height: height, accessibilityName: ImageSizeMenu.name
        ) {
            guard let view = anchor.view else {
                return
            }
            ImageSizeMenu.toggle(opener: opener, anchor: view, current: current, original: original, onChoose: onChoose)
        }
        .fixedSize()
        .background(MenuAnchorReader(anchor: anchor, opener: opener))
    }
}

/// Holds the AppKit view behind a SwiftUI control, for placing its menu.
@MainActor
final class MenuAnchor {
    /// The view, while the control is in a window.
    weak var view: NSView?
}

/// The empty view behind a control that opens a menu; it knows which
/// control it stands for (a snapshot run finds the control by it).
final class MenuAnchorView: NSView {
    /// Identifies the control among the menu's openers.
    var opener: String?
}

/// Placed behind a control (`.background`): gives its AppKit view to a `MenuAnchor`.
struct MenuAnchorReader: NSViewRepresentable {
    /// Receives the view.
    let anchor: MenuAnchor
    /// Identifies the control among the menu's openers.
    let opener: String

    /// Create the view and hand it over.
    ///
    /// - Parameter context: Unused.
    /// - Returns: An empty view the size of the control.
    func makeNSView(context: Context) -> MenuAnchorView {
        let view: MenuAnchorView = MenuAnchorView()
        view.opener = opener
        anchor.view = view
        return view
    }

    /// Hand the view over again (the anchor may be a new one).
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - context: Unused.
    func updateNSView(_ view: MenuAnchorView, context: Context) {
        view.opener = opener
        anchor.view = view
    }
}
