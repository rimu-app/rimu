import SwiftUI

/// The Figma "Toolbar" over the list and reading pane: 52 high, bg/window,
/// a bottom hairline. Over the list stand the title (Headline: the mailbox, or the
/// mail tab's subject) and, at the list's right edge, the quick filter buttons;
/// over the reading pane the search field, from where the message starts, and
/// the palette button, Receive mail and the compose button (Figma "62 · Titles
/// under icons"). With titles under icons the palette's ⌘K keycap is an icon
/// button like its neighbours.
///
/// In a small window (Figma "Reading view, small window") the filters follow
/// the title, both sides take only the width they need and the search field,
/// 16 from both, gets the rest.
struct MainToolbar: View {
    /// The main window model.
    let model: AppModel
    /// The window's focus.
    var focus: FocusState<PaneFocus?>.Binding
    /// Whether the sidebar is hidden (the traffic lights then sit over the toolbar).
    let sidebarHidden: Bool
    /// Shows the sidebar again.
    let onShowSidebar: () -> Void
    /// Whether the window shows titles under icons.
    @Environment(\.showsIconTitles) private var showsIconTitles: Bool

    /// Title, search and actions.
    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                if sidebarHidden {
                    IconButton(icon: .sidebar, title: "Show Sidebar", tooltip: "Show sidebar", action: onShowSidebar)
                }
                Text(title)
                    .font(Typography.headline)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(18))
                if !isSmall {
                    Spacer(minLength: 0)
                }
                if model.showsQuickFilterButtons {
                    QuickFilterButtons(model: model)
                        .padding(.leading, 4)
                }
            }
            .padding(.trailing, isSmall ? 0 : MainToolbarLayout.listSideTrailing)
            .frame(maxWidth: isSmall ? nil : listSideWidth, alignment: .leading)
            // It has its width before the search field grows.
            .layoutPriority(1)
            gap
            SearchField(model: model, focus: focus, maxWidth: isSmall ? 560 : .infinity)
            gap
            HStack(spacing: 4) {
                paletteButton
                IconButton(icon: .refresh, title: "Receive Mail", tooltip: "Receive mail (⌘R)", caption: "Receive") {
                    model.start(.sync)
                }
                .disabled(!model.canPerform(.sync))
                IconButton(icon: .compose, title: "New Message", tooltip: "New message (C)", caption: "New Message") {
                    model.start(.compose)
                }
                .disabled(!model.canPerform(.compose))
            }
            .fixedSize()
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, 12)
        .frame(height: Metrics.scaled(52))
        .background(Palette.window)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }

    /// Whether the window is too small for the sidebar's column.
    private var isSmall: Bool {
        model.columns.isSmallWindow
    }

    /// The space beside the search field: 16, or more in a small window,
    /// where the field has a widest size and stays in the middle.
    private var gap: some View {
        Spacer(minLength: MainToolbarLayout.gap)
            .frame(maxWidth: isSmall ? nil : MainToolbarLayout.gap)
            // The field takes what it can use first.
            .layoutPriority(-1)
    }

    /// Opens the command palette: the ⌘K keycap, or an icon with a title like its neighbours.
    @ViewBuilder private var paletteButton: some View {
        if showsIconTitles {
            IconButton(icon: .command, title: "Command palette", tooltip: "Command palette (⌘K)", caption: "Commands") {
                model.start(.openCommandPalette)
            }
        } else {
            Button {
                model.start(.openCommandPalette)
            } label: {
                Keycap(text: "⌘K")
            }
            .buttonStyle(.plain)
            .help("Command palette (⌘K)")
            .accessibilityLabel("Command palette")
        }
    }

    /// The space before the title: beside a hidden sidebar, clear of the traffic lights.
    private var leadingPadding: CGFloat {
        sidebarHidden ? 80 : 16
    }

    /// The width of the title and the filters over the list.
    private var listSideWidth: CGFloat {
        MainToolbarLayout.listSideWidth(
            listWidth: model.columns.shownListWidth, leadingPadding: leadingPadding,
            filtersWidth: QuickFilterButtons.width(titled: showsIconTitles))
    }

    /// The title: the mail tab's subject, else the mailbox tab's title.
    private var title: String {
        model.toolbarTitle
    }
}

/// Where the toolbar's parts stand in a window with room for the sidebar.
@MainActor
enum MainToolbarLayout {
    /// The space on each side of the search field.
    static let gap: CGFloat = 16
    /// The space after the filters, which puts them 8 inside the list's right edge.
    static let listSideTrailing: CGFloat = 32
    /// The least that is kept for the title and, beside a hidden sidebar, the sidebar button.
    private static let titleNeeds: CGFloat = 120

    /// The width of the title and the filters, so that the search field
    /// starts where the message in the reading pane does. Over a narrow list
    /// it is wider, for the title, and the search field starts further right.
    ///
    /// - Parameters:
    ///   - listWidth: The message list's width.
    ///   - leadingPadding: The toolbar's space before the title.
    ///   - filtersWidth: The filter buttons' width.
    /// - Returns: The width, `listSideTrailing` included.
    static func listSideWidth(listWidth: CGFloat, leadingPadding: CGFloat, filtersWidth: CGFloat) -> CGFloat {
        let aligned: CGFloat = listWidth + ReadingPaneView.mailboxSidePadding - gap - leadingPadding
        return max(aligned, Metrics.scaled(titleNeeds) + filtersWidth + listSideTrailing)
    }
}
