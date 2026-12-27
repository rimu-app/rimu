import AppKit
import RimuCore

/// Snapshot aid for Figma "35 · Folder management": puts the sidebar's
/// sample labels (`DevSnapshot.showSampleLabels`, "open": Clients open on
/// Acme, Invoices selected) into one state of the design, in memory only.
/// Nothing here calls the service's create, rename or delete: the field,
/// the confirmation and the toasts are set on the models directly, and the
/// menus are opened by a real right-click (`RIMU_SNAPSHOT_RIGHT_CLICK_AT`).
@MainActor
enum FolderSnapshotSample {
    /// The states `RIMU_SNAPSHOT_FOLDERS` names.
    enum State: String, CaseIterable {
        /// Menus are enabled; the right-click comes from `RIMU_SNAPSHOT_RIGHT_CLICK_AT`.
        case menu
        /// As `menu`, with the folder wording by default (a role folder's menu).
        case menuRole = "menu-role"
        /// As `menu`, for the "Labels" header or the account row.
        case menuHeader = "menu-header"
        /// As `menu`, every line disabled (offline).
        case menuOffline = "menu-offline"
        /// The labels of Figma "Folder levels", all can be changed.
        case levels
        /// As `levels`, while the account is offline.
        case levelsOffline = "levels-offline"
        /// As `levels`, in an order of the user's own: Receipts, Clients, Suppliers.
        case ordered
        /// As `levels`, with the picker of where "Acme" can go.
        case move
        /// A new row inside "Clients", its name selected.
        case naming
        /// "Receipts" being renamed in place.
        case renaming
        /// The confirmation for "Receipts" with 128 conversations.
        case confirm
        /// The confirmation for "Clients" with "Acme" and 342 conversations.
        case confirmSubfolders = "confirm-subfolders"
        /// As `confirmSubfolders`, with 2 rules.
        case confirmRules = "confirm-rules"
        /// 'Label “New Label” created' with Undo.
        case toastCreated = "toast-created"
        /// 'Renamed to “Receipts 2026”' with Undo.
        case toastRenamed = "toast-renamed"
        /// '… “Receipts” deleted' with Undo (an empty one).
        case toastDeleted = "toast-deleted"
        /// '… “Receipts” deleted' without Undo (it had mail).
        case toastDeletedMail = "toast-deleted-mail"
        /// "Rename failed: a folder with this name exists".
        case failed

        /// Whether it shows the labels of Figma "Folder levels".
        var showsLevels: Bool {
            switch self {
            case .levels, .levelsOffline, .ordered, .move:
                return true
            case .menu, .menuRole, .menuHeader, .menuOffline, .naming, .renaming, .confirm, .confirmSubfolders, .confirmRules,
                .toastCreated, .toastRenamed, .toastDeleted, .toastDeletedMail, .failed:
                return false
            }
        }

        /// Whether the account is offline in it.
        var isOffline: Bool {
            switch self {
            case .menuOffline, .levelsOffline:
                return true
            case .menu, .menuRole, .menuHeader, .levels, .ordered, .move, .naming, .renaming, .confirm, .confirmSubfolders,
                .confirmRules, .toastCreated, .toastRenamed, .toastDeleted, .toastDeletedMail, .failed:
                return false
            }
        }
    }

    /// Show the state `RIMU_SNAPSHOT_FOLDERS` asks for, if any, with the
    /// wording `RIMU_SNAPSHOT_FOLDERS_KIND` asks for (`label` or `folder`).
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The main window model.
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let state = environment["RIMU_SNAPSHOT_FOLDERS"].flatMap(State.init(rawValue:)) else {
            return
        }
        let isLabel: Bool = isLabel(environment["RIMU_SNAPSHOT_FOLDERS_KIND"], state: state)
        await DevSnapshot.showSampleLabels(state.showsLevels ? "levels" : "open", in: model)
        let accounts: [AccountInfo] = model.sidebar.accounts
        guard let account = accounts.dropFirst().first ?? accounts.first else {
            return
        }
        model.sidebar.showUsesLabelsForSnapshot(isLabel, accountID: account.id)
        model.folderBlockForSnapshot = .some(state.isOffline ? .offline : nil)
        show(state, accountID: account.id, isLabel: isLabel, in: model)
    }

    /// Whether the wording is Gmail's.
    ///
    /// - Parameters:
    ///   - kind: `label`, `folder` or unset.
    ///   - state: The state (a role folder's menu defaults to folders).
    /// - Returns: `true` for labels.
    static func isLabel(_ kind: String?, state: State) -> Bool {
        switch kind {
        case "label":
            return true
        case "folder":
            return false
        default:
            // Unset or unknown: labels, except the role folder's menu, which Gmail lacks.
            return state != .menuRole
        }
    }

    /// Put the models into a state.
    ///
    /// - Parameters:
    ///   - state: The state.
    ///   - accountID: The sample labels' account.
    ///   - isLabel: Gmail wording.
    ///   - model: The main window model.
    private static func show(_ state: State, accountID: Int64, isLabel: Bool, in model: AppModel) {
        // The sample labels' ids (`DevSnapshot.showSampleLabels`).
        let clients: Int64 = -1
        let acme: Int64 = -2
        let receipts: Int64 = -4
        switch state {
        case .menu, .menuRole, .menuHeader, .menuOffline, .levels, .levelsOffline:
            break
        case .ordered:
            model.sidebar.setLabelOrder(LabelOrder(levels: ["": ["Receipts", "Clients", "Suppliers"]]), account: accountID)
        case .move:
            model.openFolderMovePicker(for: .folder(accountID: accountID, mailboxID: acme))
        case .naming:
            model.beginNewFolder(in: .folder(accountID: accountID, mailboxID: clients))
        case .renaming:
            model.beginRenameFolder(.folder(accountID: accountID, mailboxID: receipts))
        case .confirm:
            model.folderDelete = request(
                accountID: accountID, mailboxID: receipts, name: "Receipts", isLabel: isLabel,
                summary: FolderDeleteSummary(conversations: 128, subfolders: [], rules: 0))
        case .confirmSubfolders, .confirmRules:
            model.folderDelete = request(
                accountID: accountID, mailboxID: clients, name: "Clients", isLabel: isLabel,
                summary: FolderDeleteSummary(
                    conversations: 342, subfolders: ["Acme"], rules: state == .confirmRules ? 2 : 0))
        case .toastCreated:
            let name: String = FolderDeleteText.newName(isLabel: isLabel)
            model.undo.announce(
                UndoOffer(
                    kind: .folderCreated(accountID: accountID, mailboxID: clients, name: name, isLabel: isLabel),
                    label: FolderDeleteText.created(name, isLabel: isLabel), accountID: accountID))
        case .toastRenamed:
            model.undo.announce(
                UndoOffer(
                    kind: .folderRenamed(
                        accountID: accountID, mailboxID: receipts, path: "Receipts 2026", from: "Receipts",
                        to: "Receipts 2026"),
                    label: FolderDeleteText.renamed("Receipts 2026"), accountID: accountID))
        case .toastDeleted:
            let restore: DeletedFolder = DeletedFolder(
                accountID: accountID, parentID: nil, isTopLevel: true, serverName: "Receipts", path: "Receipts",
                name: "Receipts", isLabel: isLabel)
            model.undo.announce(
                UndoOffer(
                    kind: .folderDeleted(restore), label: FolderDeleteText.deleted("Receipts", isLabel: isLabel),
                    accountID: accountID))
        case .toastDeletedMail:
            model.undo.announce(
                UndoOffer(kind: .done, label: FolderDeleteText.deleted("Receipts", isLabel: isLabel), accountID: accountID))
        case .failed:
            model.showFailure(FolderDeleteText.failed(.rename, reason: "a folder with this name exists"))
        }
    }

    /// A confirmation for a sample label.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - mailboxID: The sample label.
    ///   - name: Its name (top level, so also its path).
    ///   - isLabel: Gmail wording.
    ///   - summary: What the sample says goes with it.
    /// - Returns: The request.
    private static func request(
        accountID: Int64, mailboxID: Int64, name: String, isLabel: Bool, summary: FolderDeleteSummary
    ) -> FolderDeleteRequest {
        FolderDeleteRequest(
            accountID: accountID, mailboxID: mailboxID, path: name, name: name, isLabel: isLabel, summary: summary,
            restore: DeletedFolder(
                accountID: accountID, parentID: nil, isTopLevel: true, serverName: name, path: name, name: name,
                isLabel: isLabel))
    }
}
