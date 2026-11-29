import SwiftUI

/// The Figma "Search" field: 32 high, radius 8, bg/inset, icon/search, a `/` keycap.
/// `/` focuses it; Esc clears it. While it has the keyboard it takes the
/// focused look of `SearchFieldStyle` (bg/surface, accent stroke and ring, "esc").
struct SearchField: View {
    /// The main window model.
    let model: AppModel
    /// The window's focus.
    var focus: FocusState<PaneFocus?>.Binding
    /// Whether the text field has the keyboard, as AppKit reports it.
    @State private var isFocused: Bool = false

    /// Search icon, text field, and a `/` keycap or a clear button.
    var body: some View {
        HStack(spacing: 8) {
            IconView(.search, color: Palette.textTertiary)
            TextField("", text: text, prompt: Text("Search mail").foregroundStyle(Palette.textTertiary))
                .textFieldStyle(.plain)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .focused(focus, equals: .search)
                .background(TextFieldFocuser(token: model.searchFocusToken))
                .background(TextFieldFocusObserver { isFocused = $0 })
                .onExitCommand {
                    Task { await model.clearSearch() }
                }
                .accessibilityLabel("Search mail")
            if isFocused {
                Keycap(text: style.keycap)
            } else if model.searchText.isEmpty {
                Keycap(text: style.keycap)
                    .help("Press / to search")
            } else {
                Button {
                    Task { await model.clearSearch() }
                } label: {
                    IconView(.x, size: 16, color: Palette.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search (Esc)")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 6)
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(height: 32)
        .frame(minWidth: 240, idealWidth: 560, maxWidth: 560)
        .background(style.fill, in: RoundedRectangle(cornerRadius: SearchFieldStyle.cornerRadius, style: .continuous))
        .overlay {
            if let stroke = style.stroke {
                RoundedRectangle(cornerRadius: SearchFieldStyle.cornerRadius, style: .continuous)
                    .strokeBorder(stroke.color, lineWidth: stroke.width)
            }
        }
        .overlay {
            if let ring = style.ring {
                RoundedRectangle(cornerRadius: SearchFieldStyle.ringCornerRadius, style: .continuous)
                    .strokeBorder(ring.color, lineWidth: ring.width)
                    .padding(-ring.width)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The look for the current focus state.
    private var style: SearchFieldStyle {
        SearchFieldStyle(isFocused: isFocused)
    }

    /// The field text; edits go through the model's debounced search.
    private var text: Binding<String> {
        Binding(
            get: { model.searchText },
            set: { model.updateSearch($0) }
        )
    }
}
