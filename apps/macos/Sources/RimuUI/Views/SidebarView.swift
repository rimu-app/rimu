import RimuCore
import SwiftUI

/// The sidebar, after the Figma "Sidebar" component: a 52 pt title bar row
/// with the collapse button, the Mailboxes group (unified smart mailboxes),
/// Accounts (each expanding to its mailboxes and folders or labels), Saved
/// searches (while there are any, or one is being named), then the
/// sync status (nothing without an account).
///
/// Built from plain stacks of `SidebarItem` buttons rather than a sidebar
/// `List`, so row height, insets and selection colour are exactly the design's.
struct SidebarView: View {
    /// The main window model.
    let model: AppModel
    /// Collapses the sidebar.
    let onCollapse: () -> Void
    /// Finds the saved search under a right-click, for its menu.
    @State private var rightClicks: RowRightClicks = RowRightClicks()

    /// The sidebar column.
    var body: some View {
        VStack(spacing: 1) {
            titleBar
            if let error = model.sidebar.loadError, model.sidebar.sections.isEmpty {
                EmptyStateView(icon: .alert, title: "Mailboxes unavailable", message: error)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 1) {
                        mailboxes
                        accounts
                        savedSearches
                    }
                }
                .scrollIndicators(.never)
            }
            Spacer(minLength: 0)
            if !model.hasNoAccount {
                StatusLine(
                    status: model.statusLineStatus,
                    statusText: model.statusLineText,
                    pushStatus: model.push.statusText,
                    signInAccount: signInFailedAccount.map(AccountText.name(of:)),
                    onFixSignIn: signInFailedAccount.map { account in
                        { model.beginSignInFix(for: account.id) }
                    },
                    onOpenActivity: { Task { await model.perform(.showActivity) } },
                    onRetry: model.canPerform(.sync) ? { Task { await model.perform(.sync) } } : nil
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.sidebar)
        .background(RowRightClickArea(clicks: rightClicks))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Palette.borderSubtle).frame(width: 1)
        }
        .onAppear(perform: watchRightClicks)
    }

    /// Open a mailbox's, a saved search's or a folder row's menu for a right-click on its row. The menu
    /// opens after every other click watcher has seen the click, so the
    /// message list's "a right-click elsewhere closes the menu" does not
    /// close this one.
    private func watchRightClicks() {
        let model: AppModel = self.model
        rightClicks.onRow = { subject, point, window in
            if let menu = model.rowMenu, RowMenu.frame(of: menu, in: window, scale: Metrics.factor).contains(point) {
                return
            }
            switch subject {
            case .savedSearch(let id):
                DispatchQueue.main.async {
                    model.openSavedSearchMenu(id, at: point)
                }
            case .folder(let folder):
                DispatchQueue.main.async {
                    model.openFolderMenu(folder, at: point)
                }
            case .smartMailbox(let kind):
                DispatchQueue.main.async {
                    model.openSmartMailboxMenu(kind, at: point)
                }
            case .conversation, .child, .outgoing:
                return
            }
        }
    }

    /// The account whose sign-in was refused (live updates first, then sync), if any.
    private var signInFailedAccount: AccountInfo? {
        guard let id = model.push.loginFailedAccount ?? model.sync.signInFailedAccounts.min() else {
            return nil
        }
        return model.sidebar.accounts.first { $0.id == id }
    }

    /// The 52 pt row holding the traffic lights (drawn by the system) and the collapse button.
    private var titleBar: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            IconButton(icon: .sidebar, title: "Hide Sidebar", tooltip: "Hide sidebar", action: onCollapse)
        }
        .frame(height: Metrics.scaled(52))
    }

    /// The smart mailboxes, unified across accounts; no header.
    private var mailboxes: some View {
        VStack(spacing: 1) {
            // "Snoozed" shows only while something is snoozed, with how many (Figma 496:60188).
            ForEach(model.sidebar.smart.filter { $0.kind != .snoozed || $0.total > 0 }, id: \.kind) { smart in
                let selection: SidebarSelection = .smart(smart.kind)
                SidebarItem(
                    title: SmartMailboxText.title(of: smart.kind),
                    count: model.smartRowCount(smart),
                    isSelected: model.isSmartRowSelected(smart.kind),
                    action: { choose(selection) },
                    leading: { IconView(SmartMailboxText.icon(of: smart.kind)) }
                )
                .rowMenu(
                    .smartMailbox(smart.kind), clicks: rightClicks, ringed: model.rowMenuRing == .smartMailbox(smart.kind),
                    cornerRadius: 6)
                .sidebarRowAccessibility(model: model, subject: .smartMailbox(smart.kind))
                if smart.kind == .sent && model.showsOutboxRow {
                    outboxRow
                }
            }
        }
    }

    /// The Outbox row (Figma "Outbox item"), directly under Sent: the
    /// number of waiting messages as its count; shown while messages wait
    /// or while it is selected.
    private var outboxRow: some View {
        SidebarItem(
            title: "Outbox",
            count: UInt32(clamping: model.outbox.waitingCount),
            isSelected: model.sidebar.selection == .outbox,
            action: { choose(.outbox) },
            leading: { IconView(.outbox) }
        )
    }

    /// One disclosure row per account; expanded accounts show their mailboxes.
    @ViewBuilder
    private var accounts: some View {
        if !model.sidebar.sections.isEmpty {
            SidebarSectionHeader(title: "Accounts")
            VStack(spacing: 1) {
                ForEach(Array(model.sidebar.sections.enumerated()), id: \.element.id) { index, section in
                    let expanded: Bool = model.sidebar.isExpanded(section.id)
                    let subject: FolderMenuSubject = .account(section.id)
                    SidebarAccountRow(
                        title: section.name,
                        count: section.inbox?.unread ?? 0,
                        index: index,
                        isExpanded: expanded,
                        tooltip: section.account.email,
                        action: { model.sidebar.toggleExpanded(section.id) }
                    )
                    .rowMenu(.folder(subject), clicks: rightClicks, ringed: model.rowMenuRing == .folder(subject), cornerRadius: 6)
                    .sidebarFolderAccessibility(model: model, subject: subject)
                    if expanded {
                        SidebarAccountItems(model: model, section: section, rightClicks: rightClicks, choose: choose)
                    }
                }
            }
        }
    }

    /// The saved searches (Figma "Saved searches" in the Sidebar): a header
    /// and one row per saved search with the search icon and no count, in
    /// the order they were saved; a search being saved is one more row at
    /// the end, as a name field. Hidden while there is nothing to show.
    @ViewBuilder
    private var savedSearches: some View {
        let saved: SavedSearchesModel = model.savedSearches
        if !saved.items.isEmpty || saved.newRow != nil {
            SidebarSectionHeader(title: SavedSearchText.header)
            VStack(spacing: 1) {
                ForEach(saved.items, id: \.id) { item in
                    if saved.renamedID == item.id {
                        nameField(label: "Name of \(item.name)")
                    } else {
                        SidebarItem(
                            title: item.name,
                            count: 0,
                            isSelected: model.activeSavedSearchID == item.id,
                            tooltip: item.query,
                            action: { Task { await model.openSavedSearch(item.id) } },
                            leading: { IconView(.search) }
                        )
                        .rowMenu(
                            .savedSearch(item.id), clicks: rightClicks,
                            ringed: model.rowMenuRing == .savedSearch(item.id), cornerRadius: 6)
                    }
                }
                if saved.newRow != nil {
                    nameField(label: "Name of the saved search")
                }
            }
        }
    }

    /// The row being named: a new saved search, or one being renamed.
    ///
    /// - Parameter label: What the field is called for assistive technology.
    /// - Returns: The name field.
    private func nameField(label: String) -> some View {
        SidebarNameField(
            text: Binding(get: { model.savedSearches.editText }, set: { model.savedSearches.editText = $0 }),
            token: model.savedSearches.editToken,
            label: label,
            onCommit: { Task { await model.commitSavedSearchEdit() } },
            onCancel: { model.cancelSavedSearchEdit() },
            leading: { IconView(.search) }
        )
    }

    /// Select a row unless it is already selected.
    ///
    /// - Parameter selection: The row.
    private func choose(_ selection: SidebarSelection) {
        guard selection != model.sidebar.selection else {
            return
        }
        Task { await model.select(selection) }
    }
}
