import SwiftUI

/// The search field at the top of the window. `/` focuses it; Esc clears it.
struct SearchField: View {
    /// The main window model.
    let model: AppModel
    /// The window's focus.
    var focus: FocusState<PaneFocus?>.Binding

    /// Magnifier, text field, and a `/` hint or a clear button.
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Palette.textTertiary)
            TextField("Search mail", text: text)
                .textFieldStyle(.plain)
                .font(Typography.body)
                .focused(focus, equals: .search)
                .onExitCommand {
                    Task { await model.clearSearch() }
                }
            if model.searchText.isEmpty {
                Text("/")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(width: 16, height: 16)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Palette.borderStrong, lineWidth: 0.5))
                    .help("Press / to search")
            } else {
                Button {
                    Task { await model.clearSearch() }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search (Esc)")
            }
        }
        .padding(.horizontal, 8)
        .frame(minWidth: 240, idealWidth: 420, maxWidth: 520, minHeight: 26)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    /// The field text; edits go through the model's debounced search.
    private var text: Binding<String> {
        Binding(
            get: { model.searchText },
            set: { model.updateSearch($0) }
        )
    }
}
