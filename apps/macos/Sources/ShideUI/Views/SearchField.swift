import SwiftUI

/// The Figma "Search" field: 32 high, radius 8, bg/inset, icon/search, a `/` keycap.
/// `/` focuses it; Esc clears it.
struct SearchField: View {
    /// The main window model.
    let model: AppModel
    /// The window's focus.
    var focus: FocusState<PaneFocus?>.Binding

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
                .onExitCommand {
                    Task { await model.clearSearch() }
                }
                .accessibilityLabel("Search mail")
            if model.searchText.isEmpty {
                Keycap(text: "/")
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
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The field text; edits go through the model's debounced search.
    private var text: Binding<String> {
        Binding(
            get: { model.searchText },
            set: { model.updateSearch($0) }
        )
    }
}
