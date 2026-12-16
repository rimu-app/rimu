import SwiftUI

/// The Figma "Toolbar" over the list and reading pane: 52 high, bg/window,
/// a bottom hairline, the title (Headline: the mailbox, or the mail tab's subject) at left, with the quick
/// filter buttons 10 after a mailbox's title (Figma "43 · Quick filters"), the search field in
/// the middle and, at right, the palette keycap, Receive mail (Figma
/// "Receive mail · entry points") and the compose button.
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
                    .frame(height: Metrics.scaled(18))
                if model.showsQuickFilterButtons {
                    QuickFilterButtons(model: model)
                        .padding(.leading, 4)
                }
            }
            .frame(width: Metrics.scaled(200), alignment: .leading)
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
                IconButton(icon: .refresh, title: "Receive Mail", tooltip: "Receive mail (⌘R)") {
                    Task { await model.perform(.sync) }
                }
                .disabled(!model.canPerform(.sync))
                IconButton(icon: .compose, title: "New Message", tooltip: "New message (C)") {
                    Task { await model.perform(.compose) }
                }
                .disabled(!model.canPerform(.compose))
            }
            .frame(width: Metrics.scaled(200))
        }
        .padding(.leading, sidebarHidden ? 80 : 16)
        .padding(.trailing, 12)
        .frame(height: Metrics.scaled(52))
        .background(Palette.window)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }

    /// The title: the mail tab's subject, else the mailbox tab's title.
    private var title: String {
        model.toolbarTitle
    }
}
