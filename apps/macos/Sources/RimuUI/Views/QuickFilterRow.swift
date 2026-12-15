import SwiftUI

/// The quick filters over a mailbox list (Figma "Quick filters" in
/// 581:74666): one chip per filter, 6 apart, 12 from the toolbar, 4 above
/// the rows, starting 20 from the list's edge like the day headers' text.
struct QuickFilterRow: View {
    /// The main window model.
    let model: AppModel

    /// The chips.
    var body: some View {
        HStack(spacing: 6) {
            ForEach(QuickFilter.allCases, id: \.self) { filter in
                QuickFilterChip(title: filter.title, isOn: model.list.filters.contains(filter)) {
                    Task { await model.toggleQuickFilter(filter) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 12)
        .padding(.bottom, 4)
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filters")
    }
}

/// One quick filter chip: the Figma "Filter chip" (5:63) with no operator.
/// Off it is the Neutral chip (bg/inset, text/primary); on, the Active one
/// (accent/soft, text/accent) with its 12 pt x after 4. A click anywhere
/// on the chip switches the filter.
struct QuickFilterChip: View {
    /// The chip's text.
    let title: String
    /// Whether the filter is on.
    let isOn: Bool
    /// Switches the filter.
    let onToggle: () -> Void
    /// Whether the pointer is over the chip.
    @State private var isHovered: Bool = false

    /// The chip.
    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 4) {
                Text(title)
                    .foregroundStyle(isOn ? Palette.textAccent : Palette.textPrimary)
                if isOn {
                    IconView(.x, size: Metrics.scaled(12), color: Palette.textAccent)
                }
            }
            .font(Typography.callout)
            .lineLimit(1)
            .fixedSize()
            .frame(height: Metrics.scaled(16))
            .padding(.top, 3)
            .padding(.bottom, 3)
            // The component's 8 and its 2 pt gap after the empty operator.
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(FilterChipStyle(isActive: isOn, isHovered: isHovered))
        .focusable(false)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
