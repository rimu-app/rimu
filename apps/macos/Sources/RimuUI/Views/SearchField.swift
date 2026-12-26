import SwiftUI

/// The Figma "Search" field: 32 high, radius 8, bg/inset, icon/search, a `/` keycap.
/// `/` focuses it; Esc closes the hint panel, then clears it. While it has
/// the keyboard the hint panel opens under it (`SearchHintPanelView`). While it has the keyboard it takes the
/// focused look of `SearchFieldStyle` (bg/surface, accent stroke and ring, "esc").
struct SearchField: View {
    /// The main window model.
    let model: AppModel
    /// The window's focus.
    var focus: FocusState<PaneFocus?>.Binding
    /// The widest the field gets.
    var maxWidth: CGFloat = 560
    /// Whether the text field has the keyboard, as AppKit reports it.
    @State private var isFocused: Bool = false

    /// Search icon, text field, and a `/` keycap or a clear button.
    var body: some View {
        HStack(spacing: 8) {
            IconView(.search, size: Metrics.scaled(16), color: Palette.textTertiary)
            TextField("", text: text, prompt: Text("Search mail").foregroundStyle(Palette.textTertiary))
                .textFieldStyle(.plain)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .focused(focus, equals: .search)
                .background(TextFieldFocuser(token: model.searchFocusToken))
                .background(TextFieldFocusObserver { focused in
                    isFocused = focused
                    model.searchFocusChanged(focused)
                })
                .background(SearchCaretBridge(
                    request: model.searchCaretRequest,
                    onCaret: { model.searchCaretMoved(to: $0, length: $1) },
                    installReader: { model.searchCaretReader = $0 }))
                .onExitCommand {
                    model.startClearingSearch()
                }
                .accessibilityLabel("Search mail")
            if isFocused {
                Keycap(text: style.keycap)
            } else if model.searchText.isEmpty {
                Keycap(text: style.keycap)
                    .help("Press \(style.keycap) to search")
            } else {
                Button {
                    model.startClearingSearch()
                } label: {
                    IconView(.x, size: Metrics.scaled(16), color: Palette.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search (Esc)")
                .accessibilityLabel("Clear search")
            }
        }
        .searchFieldChrome(style, minWidth: Metrics.scaled(240), idealWidth: 560, maxWidth: maxWidth)
        .overlay(alignment: .topLeading) {
            // The hint panel, 6 below the field, as wide as it.
            if model.showsSearchHints, let list = model.searchHints.list {
                SearchHintPanelView(model: model, list: list)
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(y: Metrics.scaled(32) + 6)
            }
        }
    }

    /// The look for the current focus state.
    private var style: SearchFieldStyle {
        SearchFieldStyle(isFocused: isFocused, preset: model.keymap.preset)
    }

    /// The field text; edits go through the model's debounced search.
    private var text: Binding<String> {
        Binding(
            get: { model.searchText },
            set: { model.updateSearch($0) }
        )
    }
}
