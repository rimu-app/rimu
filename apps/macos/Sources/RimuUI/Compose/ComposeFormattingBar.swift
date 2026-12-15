import SwiftUI

/// The compose window's formatting toolbar (the Figma "Compose, formatting
/// toolbar" frames): a row of icon buttons between the fields and the text,
/// on the source pane's background. Padding 8 above and 18 at the sides,
/// buttons 2 apart, four groups parted by a 1x16 border/subtle line with 6 on
/// either side: Bold, Italic, Strikethrough | Heading, Quote, Code | Link,
/// Insert Image, Insert Table | Bulleted List, Numbered List | Templates
/// (the book; it opens the Templates menu, `ComposeTemplatesMenuHost`).
///
/// A button formats the editor's selection (`ComposeModel.format`), which
/// keeps or takes the keyboard; Insert Image opens the file chooser. Zen has
/// no toolbar: there the shortcuts (`⌘B`, `⌘I`, `⌘K`) do the same.
struct ComposeFormattingBar: View {
    /// The draft.
    let model: ComposeModel

    /// The four groups and their dividers.
    var body: some View {
        HStack(spacing: 2) {
            button(.bold)
            button(.italic)
            button(.strikethrough)
            divider
            button(.heading)
            button(.quote)
            button(.code)
            divider
            button(.link)
            IconButton(icon: .image, title: "Insert Image") {
                ComposePanels.chooseFiles(imagesOnly: true) { urls in
                    Task { await model.insertInlineImages(urls: urls) }
                }
            }
            button(.table)
            divider
            button(.bulletedList)
            button(.numberedList)
            divider
            IconButton(icon: .book, title: TemplateText.menuName) {
                Task { await model.toggleTemplatesMenu() }
            }
            .anchorPreference(key: TemplatesButtonBounds.self, value: .bounds) { $0 }
            .menuOpenerAccessibility(isOpen: model.templates.isMenuOpen)
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
        .padding(.horizontal, 18)
        .frame(height: Metrics.scaled(36))
        .background(Palette.surface)
    }

    /// The button of a formatting action.
    ///
    /// - Parameter format: The action.
    /// - Returns: Its icon button, with the action's name and shortcut as the tooltip.
    private func button(_ format: MarkdownFormat) -> some View {
        IconButton(icon: format.icon, title: format.title, tooltip: format.tooltip) {
            model.format(format)
        }
    }

    // MARK: Parts

    /// The line between two groups: 1x16, border/subtle, 6 on either side.
    private var divider: some View {
        Rectangle()
            .fill(Palette.borderSubtle)
            .frame(width: 1, height: Metrics.scaled(16))
            .padding(.horizontal, 6)
    }
}

/// The frame of the formatting bar's Templates button, for its menu.
struct TemplatesButtonBounds: PreferenceKey {
    /// No button (Zen).
    static let defaultValue: Anchor<CGRect>? = nil

    /// Keep the button.
    ///
    /// - Parameters:
    ///   - value: The button so far.
    ///   - nextValue: Another report of it.
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Shows a compose window's open Templates menu (Figma "Compose, Templates
/// menu" 557:70213): 240 wide, its left edge 4 left of the button's and its
/// top 4 under the formatting bar. A click outside closes it; the arrows,
/// Return and Esc go to it through the compose keys.
struct ComposeTemplatesMenuHost: ViewModifier {
    /// The menu's width.
    static let width: CGFloat = 240

    /// The draft.
    let model: ComposeModel

    /// The window with the open menu over it.
    ///
    /// - Parameter content: The window's content.
    /// - Returns: The content and the menu layer.
    func body(content: Content) -> some View {
        content.overlayPreferenceValue(TemplatesButtonBounds.self) { anchor in
            GeometryReader { proxy in
                if model.templates.isMenuOpen, let anchor {
                    let button: CGRect = proxy[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { model.closeTemplatesMenu() }
                        TextMenuCard(
                            rows: model.templates.menuRows, highlighted: model.templates.highlighted, width: Self.width,
                            name: TemplateText.menuName,
                            onHover: { model.highlightTemplatesRow($0) },
                            onChoose: { id in Task { await model.chooseTemplatesRow(id) } }
                        )
                        .offset(x: button.minX - 4, y: button.maxY + 4)
                    }
                }
            }
        }
    }
}
