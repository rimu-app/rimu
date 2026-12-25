import SwiftUI

/// The quick filters in the toolbar (Figma "Quick filters" in 585:76359):
/// one "Icon button" per filter, 2 apart, after the mailbox's title. A
/// filter that is on shows the button's Active state; a click switches it.
/// The buttons keep their size and the title shortens first.
struct QuickFilterButtons: View {
    /// The main window model.
    let model: AppModel

    /// The buttons.
    var body: some View {
        HStack(spacing: 2) {
            ForEach(QuickFilter.allCases, id: \.self) { filter in
                let isOn: Bool = model.list.filters.contains(filter)
                IconButton(icon: filter.icon, title: filter.title, isActive: isOn) {
                    model.startChanging(.list) { await model.toggleQuickFilter(filter) }
                }
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filters")
    }
}
