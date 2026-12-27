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
    /// The accounts whose Labels / Folders list is closed (open by default).
    public private(set) var collapsedFolderLists: Set<Int64>
    /// The parent labels that hide their children, by account (open by default).
    public private(set) var collapsedLabels: [Int64: Set<String>]
    /// The user's own order of labels, by account (A to Z by default).
    public private(set) var labelOrder: [Int64: LabelOrder]

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Called after every successful load with the smart mailboxes' counts (the dock badge).
    @ObservationIgnored var onLoaded: (@MainActor ([SmartMailboxInfo]) -> Void)?
    /// Called after a load that no longer lists some mailboxes as they were
    /// (`VanishedMailboxes`), once the load is over, so the app can drop
    /// what it holds for them; awaited by everyone waiting for that load.
    @ObservationIgnored var onMailboxesVanished: (@MainActor (VanishedMailboxes) async -> Void)?
    /// Renames the app is making or made that loads may not have seen yet
    /// (`expectRename`, `finishRename`).
    @ObservationIgnored private var expectedRenames: [PendingRename] = []
    /// Store reads started so far; tells which reads came after a rename.
    @ObservationIgnored private var readsStarted: Int = 0
    /// Accounts that lost folders and whose labels are not pruned yet (`pruneLabels`).
    @ObservationIgnored private var unpruned: Set<Int64> = []
    /// Mailboxes found vanished by reads whose load has not handed them on yet.
    @ObservationIgnored private var pendingVanished: VanishedMailboxes = VanishedMailboxes()
    /// Where the expanded accounts are remembered.
    @ObservationIgnored private let expansion: AccountExpansionStore
    /// Every account's icon; told the accounts in order after each load.
    @ObservationIgnored private let icons: AccountIconStore
    /// Where the closed lists and parent labels, and the labels' order, are remembered.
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
    ///   - folders: Where closed lists and parent labels, and the labels' order, are remembered (memory by default).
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
        self.collapsedFolderLists = folders.loadLists()
        self.collapsedLabels = folders.loadLabels()
        self.labelOrder = folders.loadOrder()
    }

    // MARK: Labels and folders

    /// Whether an account's Labels / Folders list is open.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: `true` when open; lists start open.
    public func isFolderListExpanded(_ accountID: Int64) -> Bool {
        !collapsedFolderLists.contains(accountID)
    }

    /// Open or close an account's Labels / Folders list and remember it.
    /// The selection does not change, even when it is hidden.
    ///
    /// - Parameter accountID: The account.
    public func toggleFolderList(_ accountID: Int64) {
        if collapsedFolderLists.contains(accountID) {
            collapsedFolderLists.remove(accountID)
        } else {
            collapsedFolderLists.insert(accountID)
        }
        folderStore.saveLists(collapsedFolderLists)
    }

    /// Whether a parent label shows its children.
    ///
    /// - Parameters:
    ///   - path: The label's path.
    ///   - account: The account.
    /// - Returns: `true` when open; parents start open.
    public func isLabelExpanded(_ path: String, account: Int64) -> Bool {
        !(collapsedLabels[account]?.contains(path) ?? false)
    }

    /// Show or hide a parent label's children and remember it. The selection
    /// does not change, even when it is hidden.
    ///
    /// - Parameters:
    ///   - path: The label's path.
    ///   - account: The account.
    public func toggleLabel(_ path: String, account: Int64) {
        var closed: Set<String> = collapsedLabels[account] ?? []
        if closed.contains(path) {
            closed.remove(path)
        } else {
            closed.insert(path)
        }
        collapsedLabels[account] = closed.isEmpty ? nil : closed
        folderStore.saveLabels(collapsedLabels)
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
        if collapsedFolderLists.remove(accountID) != nil {
            folderStore.saveLists(collapsedFolderLists)
        }
        guard let path, var closed = collapsedLabels[accountID] else {
            return
        }
        var prefix: String = ""
        for part in path.split(separator: delimiter, omittingEmptySubsequences: true) {
            prefix = prefix.isEmpty ? String(part) : "\(prefix)\(delimiter)\(part)"
            closed.remove(prefix)
        }
        guard closed != collapsedLabels[accountID] else {
            return
        }
        collapsedLabels[accountID] = closed.isEmpty ? nil : closed
        folderStore.saveLabels(collapsedLabels)
    }

    /// Move the remembered closed state of a renamed or moved label and of
    /// every label under it from the old path to the new one.
    ///
    /// - Parameters:
    ///   - oldPath: The label's path before.
    ///   - newPath: Its path after it.
    ///   - accountID: The account.
    ///   - delimiter: What joins the paths' parts.
    public func moveCollapsedLabels(from oldPath: String, to newPath: String, account accountID: Int64, delimiter: Character) {
        guard let closed = collapsedLabels[accountID], oldPath != newPath else {
            return
        }
        let moved: Set<String> = Set(closed.map { SidebarFolderPaths.moved($0, from: oldPath, to: newPath, delimiter: delimiter) })
        guard moved != closed else {
            return
        }
        collapsedLabels[accountID] = moved
        folderStore.saveLabels(collapsedLabels)
    }

    /// Forget the remembered closed state of a deleted label and of every label under it.
    ///
    /// - Parameters:
    ///   - path: The deleted label's path.
    ///   - accountID: The account.
    ///   - delimiter: What joins the path's parts.
    public func forgetCollapsedLabels(under path: String, account accountID: Int64, delimiter: Character) {
        guard let closed = collapsedLabels[accountID] else {
            return
        }
        let kept: Set<String> = closed.filter { !SidebarFolderPaths.isSelfOrDescendant($0, of: path, delimiter: delimiter) }
        guard kept != closed else {
            return
        }
        collapsedLabels[accountID] = kept.isEmpty ? nil : kept
        folderStore.saveLabels(collapsedLabels)
    }

    /// Give an account's labels an order and remember it.
    ///
    /// - Parameters:
    ///   - order: The order; an empty one makes every level A to Z.
    ///   - accountID: The account.
    func setLabelOrder(_ order: LabelOrder, account accountID: Int64) {
        guard order != labelOrder[accountID] ?? LabelOrder() else {
            return
        }
        labelOrder[accountID] = order.isEmpty ? nil : order
        folderStore.saveOrder(labelOrder)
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
            labelTree(section), collapsed: collapsedLabels[section.id] ?? [], accountID: section.id)
    }

    /// Development snapshots only: show sample folders for an account and
    /// set the sidebar's open state and selection in memory (nothing is stored).
    ///
    /// - Parameters:
    ///   - folders: The sample folders.
    ///   - accountID: The account.
    ///   - listOpen: Whether the list is open.
    ///   - closedLabels: Parent labels that hide their children.
    ///   - selection: The row to select (the message list is not loaded).
    func showForSnapshot(
        folders: [MailboxInfo], accountID: Int64, listOpen: Bool, closedLabels: Set<String>, selection: SidebarSelection?
    ) {
        snapshotFolders[accountID] = folders
        sections = sections.map(applySnapshotFolders)
        expandedAccounts.insert(accountID)
        if listOpen {
            collapsedFolderLists.remove(accountID)
        } else {
            collapsedFolderLists.insert(accountID)
        }
        collapsedLabels[accountID] = closedLabels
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

    /// Forget that an account was expanded, its closed list and parent
    /// labels, and the order of its labels (a removed account).
    ///
    /// - Parameter accountID: The account.
    public func forgetExpansion(_ accountID: Int64) {
        if collapsedFolderLists.remove(accountID) != nil {
            folderStore.saveLists(collapsedFolderLists)
        }
        if collapsedLabels.removeValue(forKey: accountID) != nil {
            folderStore.saveLabels(collapsedLabels)
        }
        setLabelOrder(LabelOrder(), account: accountID)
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
        await handOnVanished()
    }

    /// Give the mailboxes found vanished to `onMailboxesVanished`, once.
    private func handOnVanished() async {
        guard !pendingVanished.isEmpty else {
            return
        }
        let vanished: VanishedMailboxes = pendingVanished
        pendingVanished = VanishedMailboxes()
        await onMailboxesVanished?(vanished)
    }

    /// Tell loads that the app is renaming a folder, keeping its id (and
    /// those of the folders under it), so its new names are not read as
    /// other folders that took those ids. Call it before asking the server,
    /// and `finishRename` once it answered.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - oldName: The folder's full server name before.
    ///   - newName: Its full server name as expected after.
    ///   - delimiter: What joins the names' parts.
    /// - Returns: The token for `finishRename`.
    public func expectRename(accountID: Int64, from oldName: String, to newName: String, delimiter: Character) -> UUID {
        let id: UUID = UUID()
        let rename: ExpectedRename = ExpectedRename(
            accountID: accountID, oldName: oldName, newName: newName, delimiter: delimiter)
        expectedRenames.append(PendingRename(id: id, rename: rename, afterRead: nil))
        return id
    }

    /// The rename announced with `expectRename` is over: keep it, with the
    /// name the server gave, until a load that began afterwards; forget it
    /// at once when it failed.
    ///
    /// - Parameters:
    ///   - id: The token `expectRename` returned.
    ///   - newName: The folder's full server name now, or `nil` when the rename failed.
    public func finishRename(_ id: UUID, newName: String?) {
        guard let index = expectedRenames.firstIndex(where: { $0.id == id }) else {
            return
        }
        guard let newName else {
            expectedRenames.remove(at: index)
            return
        }
        let old: ExpectedRename = expectedRenames[index].rename
        expectedRenames[index].rename = ExpectedRename(
            accountID: old.accountID, oldName: old.oldName, newName: newName, delimiter: old.delimiter)
        expectedRenames[index].afterRead = readsStarted
    }

    /// The mailboxes a read no longer lists as they were. A mailbox the app
    /// is renaming may show either name until a read that began after the
    /// rename finished; such renames are then forgotten.
    ///
    /// - Parameters:
    ///   - loaded: The sections just read.
    ///   - read: The read's number (`readsStarted` when it began).
    /// - Returns: The vanished mailboxes.
    private func vanished(in loaded: [AccountSection], read: Int) -> VanishedMailboxes {
        let renames: [ExpectedRename] = expectedRenames.map(\.rename)
        let withRenames: VanishedMailboxes = VanishedMailboxes.between(old: sections, new: loaded, renames: renames)
        var vanished: VanishedMailboxes = withRenames
        if !renames.isEmpty {
            // A read that began before the rename still lists the old names.
            let asBefore: VanishedMailboxes = VanishedMailboxes.between(old: sections, new: loaded)
            vanished = VanishedMailboxes(owners: withRenames.owners.filter { asBefore.contains($0.key) })
        }
        expectedRenames.removeAll { $0.afterRead.map { $0 < read } ?? false }
        return vanished
    }

    /// Forget closed parent labels, and places in the labels' order, that no
    /// longer exist in an account's tree (their folders vanished), and
    /// remember the rest.
    ///
    /// - Parameter accounts: The accounts that lost folders.
    private func pruneLabels(accounts: Set<Int64>) {
        var changed: Bool = false
        for accountID in accounts {
            let tree: [LabelNode] = sections.first { $0.id == accountID }.map(labelTree) ?? []
            setLabelOrder(order(of: accountID).pruned(to: tree), account: accountID)
            guard let closed = collapsedLabels[accountID] else {
                continue
            }
            let kept: Set<String> = closed.filter { LabelTree.node(at: $0, in: tree) != nil }
            if kept != closed {
                collapsedLabels[accountID] = kept.isEmpty ? nil : kept
                changed = true
            }
        }
        if changed {
            folderStore.saveLabels(collapsedLabels)
        }
    }

    /// Read smart mailboxes, accounts, mailboxes and counts off the main
    /// thread and show them; keeps the previous content when reading fails.
    /// Mailboxes no longer listed as they were are kept for `handOnVanished`,
    /// and the closed state and the place of labels that went with them are forgotten.
    private func readStore() async {
        let service: MailService = self.service
        readsStarted += 1
        let read: Int = readsStarted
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
            let shown: [AccountSection] = loaded.map(applySnapshotFolders)
            let vanished: VanishedMailboxes = vanished(in: shown, read: read)
            sections = shown
            if !vanished.isEmpty {
                unpruned.formUnion(vanished.accounts)
                pendingVanished.formUnion(vanished)
            }
            // A read that may still show a renamed folder's old name says
            // nothing about its new one: the next read decides.
            let settled: Set<Int64> = unpruned.subtracting(expectedRenames.map(\.rename.accountID))
            pruneLabels(accounts: settled)
            unpruned.subtract(settled)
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
