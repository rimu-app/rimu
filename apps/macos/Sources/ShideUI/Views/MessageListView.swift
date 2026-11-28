import ShideCore
import SwiftUI

/// The message list: mailbox rows or search results, loaded in windows as the user scrolls.
struct MessageListView: View {
    /// The main window model.
    let model: AppModel
    /// The window's focus, so clicking the list gives it the keyboard.
    var focus: FocusState<PaneFocus?>.Binding

    /// Rows, or the right empty or error state.
    var body: some View {
        VStack(spacing: 0) {
            if let error = model.list.loadError {
                errorBanner(error)
            }
            content
        }
        .background(Palette.window)
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
    }

    /// The rows or an empty state.
    @ViewBuilder
    private var content: some View {
        let list: MessageListModel = model.list
        if model.sidebar.hasLoaded && model.sidebar.sections.isEmpty && model.sidebar.loadError == nil {
            EmptyStateView(
                systemImage: "person.crop.circle.badge.plus",
                title: "No accounts yet",
                message: "Add an account with the `shide` CLI for now."
            )
        } else if list.rows.isEmpty && !list.isLoading && list.loadError == nil {
            emptyState
        } else {
            rows
        }
    }

    /// The scrolling rows; the selection is kept in view.
    private var rows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.list.rows, id: \.id) { row in
                        MessageRowView(row: row, isSelected: row.id == model.list.selectedID)
                            .id(row.id)
                            .onTapGesture {
                                focus.wrappedValue = .list
                                Task { await model.open(row.id) }
                            }
                            .onAppear {
                                Task { await model.rowAppeared(row.id) }
                            }
                    }
                    if model.list.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .padding(12)
                    }
                }
                .padding(8)
            }
            .focusable()
            .focusEffectDisabled()
            .focused(focus, equals: .list)
            .onChange(of: model.list.selectedID) { _, id in
                guard let id else {
                    return
                }
                proxy.scrollTo(id)
            }
        }
    }

    /// The empty mailbox or no-results state.
    @ViewBuilder
    private var emptyState: some View {
        switch model.list.source {
        case .none:
            EmptyStateView(systemImage: "tray", title: "No mailbox selected")
        case .mailbox:
            EmptyStateView(systemImage: "tray", title: "Nothing here", message: "This mailbox is empty.")
        case .search(let query):
            EmptyStateView(
                systemImage: "magnifyingglass",
                title: "No results",
                message: "Nothing matches “\(query)”. Press Esc to go back."
            )
        }
    }

    /// A one-line error above the rows.
    ///
    /// - Parameter message: The error text.
    /// - Returns: The banner.
    private func errorBanner(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(Typography.callout)
            .foregroundStyle(Palette.warning)
            .lineLimit(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.inset)
    }

    /// The window title: the mailbox name or "Search".
    private var title: String {
        switch model.list.source {
        case .none:
            return "Shide"
        case .mailbox(let id):
            return model.sidebar.mailbox(id: id).map(MailboxOrdering.displayName(of:)) ?? "Mailbox"
        case .search:
            return "Search"
        }
    }

    /// The window subtitle: message or result counts.
    private var subtitle: String {
        switch model.list.source {
        case .none:
            return ""
        case .mailbox(let id):
            guard let mailbox = model.sidebar.mailbox(id: id) else {
                return ""
            }
            return mailbox.unread > 0 ? "\(mailbox.unread) unread of \(mailbox.total)" : "\(mailbox.total) messages"
        case .search:
            guard let total = model.list.searchTotal else {
                return ""
            }
            return total == 1 ? "1 result" : "\(total) results"
        }
    }
}
