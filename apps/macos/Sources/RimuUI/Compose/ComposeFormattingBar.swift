import SwiftUI

/// The compose window's formatting toolbar (the Figma "Compose, formatting
/// toolbar" frames): a row of icon buttons between the fields and the text,
/// on the source pane's background. Padding 8 above and 18 at the sides,
/// buttons 2 apart, four groups parted by a 1x16 border/subtle line with 6 on
/// either side: Bold, Italic, Strikethrough | Heading, Quote, Code | Link,
/// Insert Image, Insert Table | Bulleted List, Numbered List.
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

    /// The line between two groups: 1x16, border/subtle, 6 on either side.
    private var divider: some View {
        Rectangle()
            .fill(Palette.borderSubtle)
            .frame(width: 1, height: Metrics.scaled(16))
            .padding(.horizontal, 6)
    }
}
