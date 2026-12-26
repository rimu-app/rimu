import SwiftUI

/// The quick filters in the toolbar (Figma "Quick filters" in 585:76359):
/// one "Icon button" per filter, 2 apart, after the mailbox's title. A
/// filter that is on shows the button's Active state; a click switches it.
/// The buttons keep their size and the title shortens first. With titles
/// under icons all three are equally wide.
struct QuickFilterButtons: View {
    /// The main window model.
    let model: AppModel

    /// A button's width with its title at the Default text size: what "Starred" needs.
    private static let titledWidth: CGFloat = 44
    /// The space between two buttons.
    private static let spacing: CGFloat = 2

    /// The width all buttons take at the active text size.
    ///
    /// - Parameter titled: Whether titles show under the icons.
    /// - Returns: The width.
    static func width(titled: Bool) -> CGFloat {
        let button: CGFloat = titled ? Metrics.scaled(titledWidth) : Metrics.scaled(16) + 12
        let count: CGFloat = CGFloat(QuickFilter.allCases.count)
        return count * button + (count - 1) * spacing
    }

    /// The buttons.
    var body: some View {
        HStack(spacing: Self.spacing) {
            ForEach(QuickFilter.allCases, id: \.self) { filter in
                let isOn: Bool = model.list.filters.contains(filter)
                IconButton(
                    icon: filter.icon, title: filter.title, caption: filter.caption, captionedMinWidth: Self.titledWidth,
                    isActive: isOn
                ) {
                    model.startTogglingFilter(filter)
                }
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filters")
    }
}
