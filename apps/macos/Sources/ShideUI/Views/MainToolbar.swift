import SwiftUI

/// The Figma "Toolbar" over the list and reading pane: 52 high, bg/window,
/// a bottom hairline, the list title (Headline) at left, the search field in
/// the middle and the compose button at right.
struct MainToolbar: View {
    /// The main window model.
    let model: AppModel
    /// The window's focus.
    var focus: FocusState<PaneFocus?>.Binding
    /// Whether the sidebar is hidden (the traffic lights then sit over the toolbar).
    let sidebarHidden: Bool
    /// Shows the sidebar again.
    let onShowSidebar: () -> Void

    /// Title, search and actions.
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if sidebarHidden {
                    IconButton(icon: .sidebar, title: "Show Sidebar", tooltip: "Show sidebar", action: onShowSidebar)
                }
                Text(title)
                    .font(Typography.headline)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: 18)
            }
            .frame(width: 200, alignment: .leading)
            Spacer(minLength: 8)
            SearchField(model: model, focus: focus)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                Button {
                    Task { await model.perform(.openCommandPalette) }
                } label: {
                    Keycap(text: "⌘K")
                }
                .buttonStyle(.plain)
                .help("Command palette (⌘K)")
                .accessibilityLabel("Command palette")
                IconButton(icon: .compose, title: "New Message", tooltip: "New message (C)") {
                    Task { await model.perform(.compose) }
                }
                .disabled(!model.canPerform(.compose))
            }
            .frame(width: 200)
        }
        .padding(.leading, sidebarHidden ? 80 : 16)
        .padding(.trailing, 12)
        .frame(height: 52)
        .background(Palette.window)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }

    /// The list title: the sidebar row's label, or "Search".
    private var title: String {
        switch model.list.source {
        case .none:
            return "Shide"
        case .search:
            guard let total = model.list.searchTotal else {
                return "Search"
            }
            return total == 1 ? "1 result" : "\(total) results"
        case .smart, .mailbox:
            guard let selection = model.sidebar.selection else {
                return "Mailbox"
            }
            return model.sidebar.title(of: selection)
        }
    }
}
