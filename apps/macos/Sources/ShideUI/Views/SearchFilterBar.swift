import SwiftUI

/// The search results' filter bar (Figma "Filter bar" in 156:19515): across
/// the list and the reading pane under the toolbar, bg/window, padding
/// 10/16, a 1 pt border/subtle at the bottom; the Sort chip on the right.
/// (The frame's filter chips are not built.)
struct SearchFilterBar: View {
    /// The main window model.
    let model: AppModel

    /// The bar.
    var body: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            SortChip(model: model)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .background(Palette.window)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .padding(.bottom, 1)
    }
}

/// The Sort chip (Figma 156:19737): "Sort:" (Callout, text/tertiary), the
/// order (Callout, text/primary) and a 12 pt chevron (text/tertiary), 4
/// apart, padding 3/6/3/8, radius 6; bg/selected while its menu is open,
/// bg/hover under the pointer. A click opens or closes the menu.
struct SortChip: View {
    /// The main window model.
    let model: AppModel
    /// Whether the pointer is over it.
    @State private var isHovered: Bool = false

    /// The chip.
    var body: some View {
        Button {
            model.toggleSortMenu()
        } label: {
            HStack(spacing: 4) {
                Text("Sort:")
                    .foregroundStyle(Palette.textTertiary)
                Text(model.searchSort.title)
                    .foregroundStyle(Palette.textPrimary)
                IconView(.chevronDown, size: 12, color: Palette.textTertiary)
            }
            .font(Typography.callout)
            .frame(height: 16)
            .padding(.top, 3)
            .padding(.bottom, 3)
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .background(fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .anchorPreference(key: SortChipAnchorKey.self, value: .bounds) { $0 }
        .accessibilityLabel("Sort: \(model.searchSort.title)")
    }

    /// The chip's background.
    private var fill: Color {
        if model.sortMenu != nil {
            return Palette.selected
        }
        return isHovered ? Palette.hover : Color.clear
    }
}

/// Where the Sort chip is, so the window can place its menu under it.
struct SortChipAnchorKey: PreferenceKey {
    /// No chip on screen: `nil`.
    static let defaultValue: Anchor<CGRect>? = nil

    /// Keep the chip's anchor.
    ///
    /// - Parameters:
    ///   - value: The value so far.
    ///   - nextValue: The next one.
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}
