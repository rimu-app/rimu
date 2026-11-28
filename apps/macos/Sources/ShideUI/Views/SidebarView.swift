import ShideCore
import SwiftUI

/// The sidebar: accounts with collapsible mailbox lists and the sync status line.
///
/// A seam for saved searches: add another `Section` below the accounts.
struct SidebarView: View {
    /// The main window model.
    let model: AppModel
    /// Accounts the user collapsed, by id.
    @State private var collapsed: Set<Int64> = []

    /// The mailbox list with the status line pinned to the bottom.
    var body: some View {
        Group {
            if let error = model.sidebar.loadError, model.sidebar.sections.isEmpty {
                EmptyStateView(systemImage: "exclamationmark.triangle", title: "Mailboxes unavailable", message: error)
            } else {
                List(selection: selection) {
                    ForEach(model.sidebar.sections) { section in
                        Section(isExpanded: expansion(of: section.id)) {
                            ForEach(section.mailboxes, id: \.id) { mailbox in
                                MailboxRowView(mailbox: mailbox).tag(mailbox.id)
                            }
                        } header: {
                            Text(section.account.displayName.isEmpty ? section.account.email : section.account.displayName)
                                .font(Typography.section)
                                .foregroundStyle(Palette.textTertiary)
                                .help(section.account.email)
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusLine(status: model.sync.status)
        }
    }

    /// The selected mailbox; choosing one loads it.
    private var selection: Binding<Int64?> {
        Binding(
            get: { model.sidebar.selectedMailboxID },
            set: { id in
                guard let id, id != model.sidebar.selectedMailboxID else {
                    return
                }
                Task { await model.selectMailbox(id) }
            }
        )
    }

    /// Whether an account's section is expanded.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: A binding backed by `collapsed`.
    private func expansion(of accountID: Int64) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(accountID) },
            set: { expanded in
                if expanded {
                    collapsed.remove(accountID)
                } else {
                    collapsed.insert(accountID)
                }
            }
        )
    }
}
