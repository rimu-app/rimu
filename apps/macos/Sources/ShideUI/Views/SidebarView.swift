import ShideCore
import SwiftUI

/// The sidebar, after the Figma "Sidebar" component: a 52 pt title bar row
/// with the collapse button, the Mailboxes group (unified smart mailboxes),
/// Accounts, Folders, then the aurora line and the sync status.
///
/// Built from plain stacks of `SidebarItem` buttons rather than a sidebar
/// `List`, so row height, insets and selection colour are exactly the design's.
/// A seam for saved searches: another section after Folders.
struct SidebarView: View {
    /// The main window model.
    let model: AppModel
    /// Collapses the sidebar.
    let onCollapse: () -> Void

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
                        folders
                    }
                }
                .scrollIndicators(.never)
            }
            Spacer(minLength: 0)
            StatusLine(
                status: model.sync.status,
                statusText: model.sync.progress.statusText(for: model.sync.status),
                outboxSummary: model.outbox.summary,
                outboxDetail: model.outbox.failureDetail,
                outboxHasFailures: !model.outbox.failedEntries.isEmpty,
                pushStatus: model.push.statusText,
                onFixSignIn: (model.push.loginFailedAccount ?? model.sync.signInFailedAccounts.min()).map { id in
                    { model.beginSignInFix(for: id) }
                }
            )
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.sidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Palette.borderSubtle).frame(width: 1)
        }
    }

    /// The 52 pt row holding the traffic lights (drawn by the system) and the collapse button.
    private var titleBar: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            IconButton(icon: .sidebar, title: "Hide Sidebar", tooltip: "Hide sidebar", action: onCollapse)
        }
        .frame(height: 52)
    }

    /// The smart mailboxes, unified across accounts; no header.
    private var mailboxes: some View {
        VStack(spacing: 1) {
            ForEach(model.sidebar.smart, id: \.kind) { smart in
                let selection: SidebarSelection = .smart(smart.kind)
                SidebarItem(
                    title: SmartMailboxText.title(of: smart.kind),
                    count: smart.unread,
                    isSelected: model.sidebar.selection == selection,
                    action: { choose(selection) },
                    leading: { IconView(SmartMailboxText.icon(of: smart.kind)) }
                )
            }
        }
    }

    /// One row per account, opening its inbox.
    @ViewBuilder
    private var accounts: some View {
        if !model.sidebar.sections.isEmpty {
            SidebarSectionHeader(title: "Accounts")
            VStack(spacing: 1) {
                ForEach(Array(model.sidebar.sections.enumerated()), id: \.element.id) { index, section in
                    let selection: SidebarSelection = .account(id: section.id)
                    SidebarItem(
                        title: section.account.displayName.isEmpty ? section.account.email : section.account.displayName,
                        count: section.inbox?.unread ?? 0,
                        isSelected: model.sidebar.selection == selection,
                        tooltip: section.account.email,
                        action: { choose(selection) },
                        leading: { AccountDot(index: index) }
                    )
                }
            }
        }
    }

    /// The ordinary folders of all accounts; omitted when there are none.
    @ViewBuilder
    private var folders: some View {
        let folders: [FolderEntry] = model.sidebar.folders
        if !folders.isEmpty {
            SidebarSectionHeader(title: "Folders")
            VStack(spacing: 1) {
                ForEach(folders) { folder in
                    let selection: SidebarSelection = .mailbox(id: folder.id)
                    SidebarItem(
                        title: MailboxOrdering.displayName(of: folder.mailbox),
                        count: folder.mailbox.unread,
                        isSelected: model.sidebar.selection == selection,
                        tooltip: "\(folder.mailbox.name) · \(folder.account.email)",
                        action: { choose(selection) },
                        leading: { IconView(MailboxOrdering.icon(of: folder.mailbox)) }
                    )
                }
            }
        }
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
