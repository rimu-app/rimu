import SwiftUI

/// "Save search" in the search filter bar (Figma "Save search" in 414:47187),
/// left of the Sort chip: the label (Callout, text/accent) and the command's
/// keycap, 6 apart, padding 1/8/2/8, radius 6; bg/hover under the pointer.
/// A click opens a new row in the sidebar's Saved searches for naming.
struct SaveSearchLink: View {
    /// The main window model.
    let model: AppModel
    /// Whether the pointer is over it.
    @State private var isHovered: Bool = false

    /// The link.
    var body: some View {
        Button {
            model.beginSavingSearch()
        } label: {
            HStack(spacing: 6) {
                Text(SavedSearchText.save)
                    .font(Typography.callout)
                    .foregroundStyle(Palette.textAccent)
                    .frame(height: Metrics.scaled(16))
                Keycap(text: MailCommand.saveSearch.shortcutLabel(in: model.keymap.preset))
            }
            .padding(.top, 1)
            .padding(.bottom, 2)
            .padding(.horizontal, 8)
            .background(isHovered ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(SavedSearchText.save)
    }
}
