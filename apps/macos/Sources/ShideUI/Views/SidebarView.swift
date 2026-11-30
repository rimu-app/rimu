import ShideCore
import SwiftUI

/// The sidebar, after the Figma "Sidebar" component: a 52 pt title bar row
/// with the collapse button, the Mailboxes group (unified smart mailboxes),
/// Accounts (each expanding to its mailboxes and folders or labels), then the
/// aurora line and the sync status.
///
/// Built from plain stacks of `SidebarItem` buttons rather than a sidebar
/// `List`, so row height, insets and selection colour are exactly the design's.
/// A seam for saved searches: another section after Accounts.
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
                signInAccount: signInFailedAccount.map(AccountText.name(of:)),
                onFixSignIn: signInFailedAccount.map { account in
                    { model.beginSignInFix(for: account.id) }
                },
                onOpenActivity: { Task { await model.perform(.showActivity) } }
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

    /// One disclosure row per account; expanded accounts show their mailboxes.
    @ViewBuilder
    private var accounts: some View {
        if !model.sidebar.sections.isEmpty {
            SidebarSectionHeader(title: "Accounts")
            VStack(spacing: 1) {
                ForEach(Array(model.sidebar.sections.enumerated()), id: \.element.id) { index, section in
                    let expanded: Bool = model.sidebar.isExpanded(section.id)
                    SidebarAccountRow(
                        title: section.name,
                        count: section.inbox?.unread ?? 0,
                        index: index,
                        isExpanded: expanded,
                        tooltip: section.account.email,
                        action: { model.sidebar.toggleExpanded(section.id) }
                    )
                    if expanded {
                        accountItems(section)
                    }
                }
            }
        }
    }

    /// An expanded account's items: its special mailboxes, then a "Folders" or
    /// "Labels" header with its folders, indented 14, 1 apart.
    ///
    /// - Parameter section: The account.
    /// - Returns: The indented stack.
    private func accountItems(_ section: AccountSection) -> some View {
        VStack(spacing: 1) {
            ForEach(section.items, id: \.id) { mailbox in
                item(mailbox, in: section)
            }
            let folders: [MailboxInfo] = section.folders
            if !folders.isEmpty {
                SidebarSectionHeader(title: section.foldersHeader, topPadding: 8)
                ForEach(folders, id: \.id) { mailbox in
                    item(mailbox, in: section)
                }
            }
        }
        .padding(.leading, 14)
    }

    /// One mailbox of an account as a sidebar item.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox.
    ///   - section: Its account.
    /// - Returns: The item.
    private func item(_ mailbox: MailboxInfo, in section: AccountSection) -> some View {
        let selection: SidebarSelection = .mailbox(id: mailbox.id)
        return SidebarItem(
            title: MailboxOrdering.sidebarTitle(of: mailbox),
            count: mailbox.unread,
            isSelected: model.sidebar.selection == selection,
            action: { choose(selection) },
            leading: { IconView(section.icon(of: mailbox)) }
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
