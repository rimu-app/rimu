import Foundation
import Observation
import RimuCore

/// One account and its mailboxes in sidebar order.
public struct AccountSection: Identifiable, Equatable, Sendable {
    /// The account.
    public let account: AccountInfo
    /// Its mailboxes, ordered by `MailboxOrdering`.
    public let mailboxes: [MailboxInfo]

    /// The account id.
    public var id: Int64 { account.id }

    /// The account's inbox, if it has one.
    public var inbox: MailboxInfo? {
        mailboxes.first { $0.kind == .inbox }
    }

    /// The account's name in the sidebar and titles: its label, else its display name, else its address.
    public var name: String {
        AccountText.name(of: account)
    }

    /// The special mailboxes listed first under the expanded account (Inbox,
    /// Starred, Drafts, Sent, Archive, All Mail, Spam, Trash: those it has), in order.
    public var items: [MailboxInfo] {
        mailboxes.filter { !MailboxOrdering.isOrdinaryFolder($0) }
    }

    /// The account's ordinary folders or labels, listed under `foldersHeader`.
    public var folders: [MailboxInfo] {
        mailboxes.filter(MailboxOrdering.isOrdinaryFolder)
    }

    /// The header over `folders`: "Labels" for Gmail, "Folders" otherwise.
    public var foldersHeader: String {
        account.usesLabels ? "Labels" : "Folders"
    }

    /// The icon of one of this account's mailboxes (a tag for Gmail labels).
    ///
    /// - Parameter mailbox: A mailbox of this account.
    /// - Returns: Its icon.
    public func icon(of mailbox: MailboxInfo) -> Icon {
        MailboxOrdering.icon(of: mailbox, usesLabels: account.usesLabels)
    }
}

/// What the sidebar has selected.
public enum SidebarSelection: Hashable, Sendable {
    /// A unified smart mailbox.
    case smart(SmartMailbox)
    /// One mailbox of one account (an item under an expanded account) by id.
    case mailbox(id: Int64)
    /// A parent label that is not a label of its own: the mail of every label
    /// under it ("Alarm.com" for "Alarm.com/[Notion]").
    case labelGroup(accountID: Int64, path: String)
    /// The Outbox: messages of all accounts waiting to be sent.
    case outbox
}

/// The sidebar's content: smart mailboxes and accounts with their mailboxes,
/// which accounts are expanded, and the selection.
///
/// Mirrors the Figma "Sidebar": a Mailboxes group (unified across accounts),
/// then an Accounts section where each account expands to its mailboxes and
/// its folders or labels. The Saved searches section under them is
/// `SavedSearchesModel`'s.
@MainActor
@Observable
public final class SidebarModel {
    /// The smart mailboxes, in sidebar order.
    public private(set) var smart: [SmartMailboxInfo] = []
    /// Accounts with their ordered mailboxes.
    public private(set) var sections: [AccountSection] = [] {
        didSet {
            let ids: [Int64] = sections.map(\.account.id)
            if ids != oldValue.map(\.account.id) || icons.order != ids {
                icons.sync(accounts: ids)
            }
        }
    }
    /// The selected row.
    public private(set) var selection: SidebarSelection?
    /// True once the first load finished (successfully or not).
    public private(set) var hasLoaded: Bool = false
    /// The last load error, shown in place of the sidebar.
    public private(set) var loadError: String?
    /// The accounts whose mailboxes are shown.
    public private(set) var expandedAccounts: Set<Int64>
    /// The accounts whose Labels / Folders list is open (closed by default).
    public private(set) var expandedFolderLists: Set<Int64>
    /// The parent labels that show their children, by account (closed by default).
    public private(set) var expandedLabels: [Int64: Set<String>]

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Called after every successful load with the smart mailboxes' counts (the dock badge).
    @ObservationIgnored var onLoaded: (@MainActor ([SmartMailboxInfo]) -> Void)?
    /// Where the expanded accounts are remembered.
    @ObservationIgnored private let expansion: AccountExpansionStore
    /// Every account's icon; told the accounts in order after each load.
    @ObservationIgnored private let icons: AccountIconStore
    /// Where the open lists and parent labels are remembered.
    @ObservationIgnored private let folderStore: SidebarFolderStore
    /// The load reading the store now, if any.
    @ObservationIgnored private var runningLoad: Task<Void, Never>?
    /// The one load waiting for `runningLoad` to end, shared by everyone who asked meanwhile.
    @ObservationIgnored private var queuedLoad: Task<Void, Never>?
    /// Development snapshots only: sample folders shown instead of an account's own.
    @ObservationIgnored private var snapshotFolders: [Int64: [MailboxInfo]] = [:]
    /// Development snapshots only: sample sender addresses shown instead of an account's own.
    @ObservationIgnored private var snapshotAddresses: [Int64: [SenderAddressInfo]] = [:]
    /// Development snapshots only: whether an account is shown as a Gmail (labels) account.
    @ObservationIgnored private var snapshotUsesLabels: [Int64: Bool] = [:]

    /// Create a model.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - expansion: Where expanded accounts are remembered (memory by default).
    ///   - folders: Where open lists and parent labels are remembered (memory by default).
    ///   - icons: Every account's icon (the app's by default).
    public init(
        service: MailService,
        expansion: AccountExpansionStore = AccountExpansionStore(preferences: MemoryPreferences()),
        folders: SidebarFolderStore = SidebarFolderStore(preferences: MemoryPreferences()),
        icons: AccountIconStore = .shared
    ) {
        self.service = service
        self.icons = icons
        self.expansion = expansion
        self.folderStore = folders
        self.expandedAccounts = expansion.load()
        self.expandedFolderLists = folders.loadLists()
        self.expandedLabels = folders.loadLabels()
    }

    // MARK: Labels and folders

    /// Whether an account's Labels / Folders list is open.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: `true` when open; lists start closed.
    public func isFolderListExpanded(_ accountID: Int64) -> Bool {
        expandedFolderLists.contains(accountID)
    }

    /// Open or close an account's Labels / Folders list and remember it.
    /// The selection does not change, even when it is hidden.
    ///
    /// - Parameter accountID: The account.
    public func toggleFolderList(_ accountID: Int64) {
        if expandedFolderLists.contains(accountID) {
            expandedFolderLists.remove(accountID)
        } else {
            expandedFolderLists.insert(accountID)
        }
        folderStore.saveLists(expandedFolderLists)
    }

    /// Whether a parent label shows its children.
    ///
    /// - Parameters:
    ///   - path: The label's path.
    ///   - account: The account.
    /// - Returns: `true` when open; parents start closed.
    public func isLabelExpanded(_ path: String, account: Int64) -> Bool {
        expandedLabels[account]?.contains(path) ?? false
    }

    /// Show or hide a parent label's children and remember it. The selection
    /// does not change, even when it is hidden.
    ///
    /// - Parameters:
    ///   - path: The label's path.
    ///   - account: The account.
    public func toggleLabel(_ path: String, account: Int64) {
        var open: Set<String> = expandedLabels[account] ?? []
        if open.contains(path) {
            open.remove(path)
        } else {
            open.insert(path)
        }
        expandedLabels[account] = open.isEmpty ? nil : open
        folderStore.saveLabels(expandedLabels)
    }

    /// Open an account, its Labels / Folders list and a parent label with
    /// every parent above it, and remember it (a new folder is being named
    /// inside it). Nothing that is open closes.
    ///
    /// - Parameters:
    ///   - path: The parent label's path, or `nil` to open only the account and its list.
    ///   - accountID: The account.
    ///   - delimiter: What joins the path's parts.
    public func reveal(labelPath path: String?, account accountID: Int64, delimiter: Character) {
        if expandedAccounts.insert(accountID).inserted {
            expansion.save(expandedAccounts)
        }
        if expandedFolderLists.insert(accountID).inserted {
            folderStore.saveLists(expandedFolderLists)
        }
        guard let path else {
            return
        }
        var open: Set<String> = expandedLabels[accountID] ?? []
        var prefix: String = ""
        for part in path.split(separator: delimiter, omittingEmptySubsequences: true) {
            prefix = prefix.isEmpty ? String(part) : "\(prefix)\(delimiter)\(part)"
            open.insert(prefix)
        }
        guard open != expandedLabels[accountID] ?? [] else {
            return
        }
        expandedLabels[accountID] = open
        folderStore.saveLabels(expandedLabels)
    }

    /// Move the remembered open state of a renamed label and of every label
    /// under it from the old path to the new one.
    ///
    /// - Parameters:
    ///   - oldPath: The label's path before the rename.
    ///   - newPath: Its path after it.
    ///   - accountID: The account.
    ///   - delimiter: What joins the paths' parts.
    public func moveExpandedLabels(from oldPath: String, to newPath: String, account accountID: Int64, delimiter: Character) {
        guard let open = expandedLabels[accountID], oldPath != newPath else {
            return
        }
        let moved: Set<String> = Set(open.map { SidebarFolderPaths.moved($0, from: oldPath, to: newPath, delimiter: delimiter) })
        guard moved != open else {
            return
        }
        expandedLabels[accountID] = moved
        folderStore.saveLabels(expandedLabels)
    }

    /// Forget the remembered open state of a deleted label and of every label under it.
    ///
    /// - Parameters:
    ///   - path: The deleted label's path.
    ///   - accountID: The account.
    ///   - delimiter: What joins the path's parts.
    public func forgetExpandedLabels(under path: String, account accountID: Int64, delimiter: Character) {
        guard let open = expandedLabels[accountID] else {
            return
        }
        let kept: Set<String> = open.filter { !SidebarFolderPaths.isSelfOrDescendant($0, of: path, delimiter: delimiter) }
        guard kept != open else {
            return
        }
        expandedLabels[accountID] = kept.isEmpty ? nil : kept
        folderStore.saveLabels(expandedLabels)
    }

    /// The number of labels or folders an account has (the closed header shows it).
    ///
    /// - Parameter section: The account.
    /// - Returns: The count of its ordinary folders, nested ones included.
    public func folderCount(_ section: AccountSection) -> Int {
        section.folders.count
    }

    /// The label rows to draw under an account's header: none while the list
    /// is closed, else the tree with closed parents' children hidden.
    ///
    /// - Parameter section: The account.
    /// - Returns: The rows, top to bottom.
    public func folderRows(_ section: AccountSection) -> [LabelRow] {
        guard isFolderListExpanded(section.id) else {
            return []
        }
        return LabelTree.visibleRows(
            LabelTree.build(section.folders), expanded: expandedLabels[section.id] ?? [], accountID: section.id)
    }

    /// Development snapshots only: show sample folders for an account and
    /// set the sidebar's open state and selection in memory (nothing is stored).
    ///
    /// - Parameters:
    ///   - folders: The sample folders.
    ///   - accountID: The account.
    ///   - listOpen: Whether the list is open.
    ///   - openLabels: Parent labels that show their children.
    ///   - selection: The row to select (the message list is not loaded).
    func showForSnapshot(
        folders: [MailboxInfo], accountID: Int64, listOpen: Bool, openLabels: Set<String>, selection: SidebarSelection?
    ) {
        snapshotFolders[accountID] = folders
        sections = sections.map(applySnapshotFolders)
        expandedAccounts.insert(accountID)
        if listOpen {
            expandedFolderLists.insert(accountID)
        } else {
            expandedFolderLists.remove(accountID)
        }
        expandedLabels[accountID] = openLabels
        self.selection = selection
    }

    /// Development snapshots only: show sample sender addresses for an
    /// account, in memory (nothing is stored).
    ///
    /// - Parameters:
    ///   - addresses: The samples.
    ///   - accountID: The account.
    func showAddressesForSnapshot(_ addresses: [SenderAddressInfo], accountID: Int64) {
        snapshotAddresses[accountID] = addresses
        sections = sections.map(applySnapshotFolders)
    }

    /// Development snapshots only: show an account as a Gmail account
    /// (labels) or another one (folders), in memory (nothing is stored).
    ///
    /// - Parameters:
    ///   - usesLabels: Whether it has labels.
    ///   - accountID: The account.
    func showUsesLabelsForSnapshot(_ usesLabels: Bool, accountID: Int64) {
        snapshotUsesLabels[accountID] = usesLabels
        sections = sections.map(applySnapshotFolders)
    }

    /// Replace a section's folders and addresses with snapshot samples, if any.
    ///
    /// - Parameter section: The section as loaded.
    /// - Returns: The section to show.
    private func applySnapshotFolders(_ section: AccountSection) -> AccountSection {
        var account: AccountInfo = section.account
        if let addresses = snapshotAddresses[section.id] {
            account.addresses = addresses
        }
        if let usesLabels = snapshotUsesLabels[section.id] {
            account.usesLabels = usesLabels
        }
        guard let folders = snapshotFolders[section.id] else {
            return AccountSection(account: account, mailboxes: section.mailboxes)
        }
        return AccountSection(
            account: account, mailboxes: section.mailboxes.filter { !MailboxOrdering.isOrdinaryFolder($0) } + folders)
    }

    /// Whether an account's mailboxes are shown.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: `true` when expanded; accounts start collapsed.
    public func isExpanded(_ accountID: Int64) -> Bool {
        expandedAccounts.contains(accountID)
    }

    /// Forget that an account was expanded, and its open list and parent labels (a removed account).
    ///
    /// - Parameter accountID: The account.
    public func forgetExpansion(_ accountID: Int64) {
        if expandedFolderLists.remove(accountID) != nil {
            folderStore.saveLists(expandedFolderLists)
        }
        if expandedLabels.removeValue(forKey: accountID) != nil {
            folderStore.saveLabels(expandedLabels)
        }
        guard expandedAccounts.remove(accountID) != nil else {
            return
        }
        expansion.save(expandedAccounts)
    }

    /// Expand a collapsed account or collapse an expanded one, and remember it.
    ///
    /// - Parameter accountID: The account.
    public func toggleExpanded(_ accountID: Int64) {
        if expandedAccounts.contains(accountID) {
            expandedAccounts.remove(accountID)
        } else {
            expandedAccounts.insert(accountID)
        }
        expansion.save(expandedAccounts)
    }

    /// All accounts, in order.
    public var accounts: [AccountInfo] {
        sections.map(\.account)
    }

    /// The selection on launch: All inboxes when there is any account.
    public var defaultSelection: SidebarSelection? {
        sections.isEmpty ? nil : .smart(.allInboxes)
    }

    /// The mailbox id of the selection when it is a single mailbox; `nil` for
    /// smart mailboxes and no selection.
    public var selectedMailboxID: Int64? {
        switch selection {
        case .mailbox(let id):
            return id
        case .smart, .labelGroup, .outbox, .none:
            return nil
        }
    }

    /// The list source for a selection.
    ///
    /// - Parameter selection: The sidebar row.
    /// - Returns: What the message list shows for it.
    public func source(for selection: SidebarSelection) -> ListSource {
        switch selection {
        case .smart(let kind):
            return .smart(kind)
        case .mailbox(let id):
            return .mailbox(id: id)
        case .labelGroup(let accountID, let path):
            return .mailboxes(ids: labelGroupMailboxIDs(accountID: accountID, path: path))
        case .outbox:
            return .outbox
        }
    }

    /// The mailboxes of every label under a parent, at any depth.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - path: The parent's path.
    /// - Returns: The mailbox ids; empty when the account or path is unknown.
    public func labelGroupMailboxIDs(accountID: Int64, path: String) -> [Int64] {
        guard let section = sections.first(where: { $0.id == accountID }),
            let node = LabelTree.node(at: path, in: LabelTree.build(section.folders))
        else {
            return []
        }
        return LabelTree.mailboxIDs(under: node)
    }

    /// The account owning a mailbox.
    ///
    /// - Parameter mailboxID: The mailbox.
    /// - Returns: The account, or `nil` when unknown.
    public func account(owning mailboxID: Int64) -> AccountInfo? {
        sections.first { $0.mailboxes.contains { $0.id == mailboxID } }?.account
    }

    /// Find a mailbox by id.
    ///
    /// - Parameter id: The mailbox id.
    /// - Returns: The mailbox, or `nil` when unknown.
    public func mailbox(id: Int64) -> MailboxInfo? {
        for section in sections {
            if let match = section.mailboxes.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    /// Mark a row as selected. The caller loads its messages.
    ///
    /// - Parameter selection: The row, or `nil` for none (search).
    public func select(_ selection: SidebarSelection?) {
        self.selection = selection
    }

    /// The title of a selection, for the toolbar: the smart mailbox's name,
    /// or "<Account> · <Folder>" for an account's mailbox ("Work · Invoices").
    ///
    /// - Parameter selection: The row.
    /// - Returns: Its title; "Mailbox" for a mailbox no account has.
    public func title(of selection: SidebarSelection) -> String {
        switch selection {
        case .smart(let kind):
            return SmartMailboxText.title(of: kind)
        case .mailbox(let id):
            guard let section = sections.first(where: { $0.mailboxes.contains { $0.id == id } }),
                let mailbox = section.mailboxes.first(where: { $0.id == id })
            else {
                return "Mailbox"
            }
            return "\(section.name) · \(MailboxOrdering.sidebarTitle(of: mailbox))"
        case .labelGroup(let accountID, let path):
            guard let section = sections.first(where: { $0.id == accountID }) else {
                return MailboxOrdering.leafName(of: path)
            }
            let parent: String = MailboxOrdering.leafName(of: path, delimiter: LabelTree.delimiter(of: section.folders))
            return "\(section.name) · \(parent)"
        case .outbox:
            return "Outbox"
        }
    }

    /// The unread count of a selection, for the list header and rows.
    ///
    /// - Parameter selection: The row.
    /// - Returns: Unread messages.
    public func unread(of selection: SidebarSelection) -> UInt32 {
        switch selection {
        case .smart(let kind):
            return smart.first { $0.kind == kind }?.unread ?? 0
        case .mailbox(let id):
            return mailbox(id: id)?.unread ?? 0
        case .labelGroup:
            // Not designed: a parent that is not a label shows no count.
            return 0
        case .outbox:
            // The Outbox's count is its waiting messages (`OutboxModel.waitingCount`), not unread mail.
            return 0
        }
    }

    /// Load (or reload) smart mailboxes, accounts, mailboxes and counts off the main thread.
    ///
    /// Only one load reads the store at a time, because the counts are costly
    /// on a large store: a load asked for while one runs waits for a single
    /// following load, shared with everyone else who asked meanwhile. Either
    /// way the content on return was read after the call. Keeps the previous
    /// content when loading fails.
    public func load() async {
        if let queuedLoad {
            await queuedLoad.value
            return
        }
        guard let running = runningLoad else {
            await runLoad()
            return
        }
        let queued: Task<Void, Never> = Task { @MainActor [weak self] in
            await running.value
            self?.queuedLoad = nil
            await self?.runLoad()
        }
        queuedLoad = queued
        await queued.value
    }

    /// Run one load as the running load and wait for it.
    private func runLoad() async {
        let task: Task<Void, Never> = Task { @MainActor [weak self] in
            await self?.readStore()
        }
        runningLoad = task
        await task.value
        if runningLoad == task {
            runningLoad = nil
        }
    }

    /// Read smart mailboxes, accounts, mailboxes and counts off the main
    /// thread and show them; keeps the previous content when reading fails.
    private func readStore() async {
        let service: MailService = self.service
        do {
            let (smart, loaded): ([SmartMailboxInfo], [AccountSection]) = try await Background.run {
                let sections: [AccountSection] = try service.accounts().map { account in
                    AccountSection(
                        account: account,
                        mailboxes: MailboxOrdering.sorted(try service.mailboxes(accountId: account.id))
                    )
                }
                return (try service.smartMailboxes(), sections)
            }
            self.smart = smart
            sections = loaded.map(applySnapshotFolders)
            loadError = nil
            onLoaded?(smart)
        } catch {
            loadError = "Could not load mailboxes: \(ErrorText.describe(error))"
        }
        hasLoaded = true
    }
}

/// Labels and icons of the smart mailboxes.
public enum SmartMailboxText {
    /// The sidebar label.
    ///
    /// - Parameter kind: The smart mailbox.
    /// - Returns: Its label.
    public static func title(of kind: SmartMailbox) -> String {
        switch kind {
        case .allInboxes: return "All inboxes"
        case .starred: return "Starred"
        case .snoozed: return "Snoozed"
        case .drafts: return "Drafts"
        case .sent: return "Sent"
        case .archive: return "Archive"
        case .spam: return "Spam"
        case .trash: return "Trash"
        }
    }

    /// The icon.
    ///
    /// - Parameter kind: The smart mailbox.
    /// - Returns: Its icon.
    public static func icon(of kind: SmartMailbox) -> Icon {
        switch kind {
        case .allInboxes: return .inbox
        case .starred: return .star
        case .snoozed: return .clock
        case .drafts: return .draft
        case .sent: return .send
        case .archive: return .archive
        case .spam: return .spam
        case .trash: return .trash
        }
    }
}
