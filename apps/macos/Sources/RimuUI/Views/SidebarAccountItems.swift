import AppKit
import RimuCore
import SwiftUI

/// An expanded account's items in the sidebar: its own mailboxes, then the
/// "Labels" or "Folders" header with the label tree (or a line saying there
/// are none yet), indented 14, 1 apart.
/// Every row answers a right-click with its menu: what acts on its mail,
/// then the folder lines (Figma "35 · Folder management"); a
/// folder being named or renamed shows as the name field in its place.
/// A label row can be dragged into another one, onto the header or between
/// two rows (Figma "Folder levels"): it and the rows under it dim, a ring
/// or a line shows where it lands, and Esc ends the drag.
struct SidebarAccountItems: View {
    /// The main window model.
    let model: AppModel
    /// The account.
    let section: AccountSection
    /// The sidebar's right-click finder.
    let rightClicks: RowRightClicks<RowMenuSubject>
    /// Selects a row.
    let choose: (SidebarSelection) -> Void

    /// Esc while a row is dragged.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// Whether Esc ended the drag while the button is still down.
    @State private var isCancelled: Bool = false
    /// The view behind the items, to scroll the sidebar when a row is dragged past its edge.
    @State private var anchor: RowAnchor = RowAnchor()
    /// Whether the pointer is dragging a row; it also ends when the system takes the drag away.
    @GestureState private var isDragging: Bool = false

    /// One line of the label list: a label row, or the new folder's name field.
    private enum Line: Identifiable {
        /// A label or folder row.
        case row(LabelRow)
        /// The name field of a folder being created, at a depth.
        case newRow(depth: Int)

        /// The row's path, or a fixed id for the field.
        var id: String {
            switch self {
            case .row(let row):
                return row.path
            case .newRow:
                // Not a path: paths never start with a newline.
                return "\n new"
            }
        }
    }

    /// The indented stack.
    var body: some View {
        VStack(spacing: 1) {
            ForEach(section.items, id: \.id) { mailbox in
                item(mailbox)
                if case .role(let parentID) = newRowParent, parentID == mailbox.id {
                    newField(isInTree: false).padding(.leading, 14)
                }
            }
            header
            ForEach(lines) { line in
                switch line {
                case .row(let row):
                    labelItem(row)
                        .labelDropLine(model.labelDrag.drop(in: section.id), on: row)
                        .padding(.leading, CGFloat(row.depth) * LabelDropPlanner.indent)
                        // The line reaches over the row below.
                        .zIndex(isLined(row) ? 1 : 0)
                case .newRow(let depth):
                    newField(isInTree: true)
                        .padding(.leading, CGFloat(depth) * 14)
                }
            }
            if model.sidebar.folderCount(section) == 0, model.sidebar.isFolderListExpanded(section.id), !isNamingInList {
                SidebarNoFoldersRow(isLabel: section.account.usesLabels)
            }
        }
        .padding(.leading, 14)
        .background(RowAnchorView(anchor: anchor))
        .background(WindowReader { keys.window = $0 })
        .onDisappear {
            keys.stop()
            if isDragged {
                model.labelDrag.cancel()
            }
        }
        .onChange(of: isDragged) { _, dragged in
            if dragged {
                keys.start { key in handle(key) }
            } else {
                keys.stop()
            }
        }
        .onChange(of: isDragging) { _, dragging in
            if !dragging {
                // Already dropped, unless the system took the drag away.
                model.labelDrag.cancel()
                isCancelled = false
            }
        }
    }

    /// Whether the drop line is on a row.
    ///
    /// - Parameter row: The row.
    /// - Returns: `true` while the dragged label lands at one of its edges.
    private func isLined(_ row: LabelRow) -> Bool {
        if case .between(let gap) = model.labelDrag.drop(in: section.id) {
            return gap.row == row.path
        }
        return false
    }

    /// Whether one of this account's rows is being dragged.
    private var isDragged: Bool {
        model.labelDrag.dragged?.accountID == section.id
    }

    /// The "Labels" or "Folders" header with its + button.
    private var header: some View {
        let subject: FolderMenuSubject = .folderList(accountID: section.id)
        let isRinged: Bool = model.rowMenuRing == .folder(subject)
        return SidebarFolderHeader(
            title: section.foldersHeader, count: model.sidebar.folderCount(section),
            isExpanded: model.sidebar.isFolderListExpanded(section.id)
        ) {
            model.sidebar.toggleFolderList(section.id)
        }
        .sidebarFolderAccessibility(model: model, subject: subject)
        .overlay(alignment: .trailing) {
            SidebarNewFolderButton(
                isLabel: section.account.usesLabels, isAvailable: model.canManageFolders(accountID: section.id),
                isMenuOpen: isRinged
            ) { point in
                model.pressNewFolder(accountID: section.id, menuPoint: point)
            }
        }
        .rowMenu(
            .folder(subject), clicks: rightClicks,
            ringed: isRinged || model.labelDrag.drop(in: section.id) == .into(nil), cornerRadius: 6)
        // Figma: 6 below the last item, 2 above the list (plus the stack's 1).
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    /// The parent of the new folder being named in this account, if one is.
    private var newRowParent: FolderParent?? {
        guard let new = model.folderEdit.newRow, new.accountID == section.id else {
            return nil
        }
        return .some(new.parent)
    }

    /// Whether a new folder is being named in the label list (not under one of the account's own mailboxes).
    private var isNamingInList: Bool {
        switch newRowParent {
        case .none, .some(.some(.role)):
            return false
        case .some(.none), .some(.some(.folder)):
            return true
        }
    }

    /// The label list's lines: the visible rows, with the new folder's
    /// field under its parent (at the end for the top level).
    private var lines: [Line] {
        let rows: [LabelRow] = model.sidebar.folderRows(section)
        var lines: [Line] = rows.map(Line.row)
        let parentPath: String?
        switch newRowParent {
        case .none, .some(.some(.role)):
            return lines
        case .some(.none):
            parentPath = nil
        case .some(.some(.folder(_, let path))):
            parentPath = path
        }
        let place: (index: Int, depth: Int) = SidebarFolderPaths.newRowPlace(
            in: rows, parentPath: parentPath, delimiter: LabelTree.delimiter(of: section.folders))
        lines.insert(.newRow(depth: place.depth), at: place.index)
        return lines
    }

    /// The icon of the account's folders: a tag for Gmail labels, else a folder.
    private var folderIcon: Icon {
        section.account.usesLabels ? .tag : .folder
    }

    /// The new folder's name field.
    ///
    /// - Parameter isInTree: Whether it stands in the label tree rather than under one of the account's own mailboxes.
    /// - Returns: The field.
    private func newField(isInTree: Bool) -> some View {
        nameField(
            label: FolderDeleteText.fieldLabel(renaming: nil, isLabel: section.account.usesLabels), icon: folderIcon,
            isInTree: isInTree)
    }

    /// The name field (Figma "Sidebar item", State=Editing).
    ///
    /// - Parameters:
    ///   - label: What the field is called for VoiceOver.
    ///   - icon: The row's icon.
    ///   - isInTree: Whether it stands in the label tree.
    /// - Returns: The field.
    private func nameField(label: String, icon: Icon, isInTree: Bool) -> some View {
        SidebarNameField(
            text: Binding(get: { model.folderEdit.text }, set: { model.folderEdit.text = $0 }),
            token: model.folderEdit.token,
            label: label,
            isInTree: isInTree,
            onCommit: { Task { await model.commitFolderEdit() } },
            onCancel: { model.cancelFolderEdit() },
            leading: { IconView(icon) }
        )
    }

    /// One label or folder row: a label selects its mailbox and has the
    /// folder menu; a parent that is not a label of its own selects the
    /// mail of every label under it, which is what its menu acts on.
    ///
    /// - Parameter row: The row.
    /// - Returns: The item, or the name field while it is being renamed.
    @ViewBuilder
    private func labelItem(_ row: LabelRow) -> some View {
        if let mailbox = row.mailbox, model.folderEdit.renamedID == mailbox.id {
            nameField(
                label: FolderDeleteText.fieldLabel(renaming: row.title, isLabel: section.account.usesLabels),
                icon: section.icon(of: mailbox), isInTree: true)
        } else if let mailbox = row.mailbox {
            let subject: FolderMenuSubject = .folder(accountID: section.id, mailboxID: mailbox.id)
            labelButton(row, subject: subject)
        } else {
            let subject: FolderMenuSubject = .labelGroup(accountID: section.id, path: row.path)
            labelButton(row, subject: subject)
        }
    }

    /// The row's button with its menu; dragging it moves the label or changes its place.
    ///
    /// - Parameters:
    ///   - row: The row.
    ///   - subject: What its menu acts on.
    /// - Returns: The sidebar item.
    private func labelButton(_ row: LabelRow, subject: FolderMenuSubject) -> some View {
        let selection: SidebarSelection = row.selection
        let icon: Icon = row.mailbox.map(section.icon(of:)) ?? folderIcon
        return SidebarItem(
            title: row.title,
            count: row.mailbox?.unread ?? 0,
            isSelected: model.sidebar.selection == selection,
            tooltip: row.path,
            action: { choose(selection) },
            disclosure: row.disclosure,
            onDisclosure: { model.sidebar.toggleLabel(row.path, account: section.id) },
            leading: { IconView(icon) }
        )
        .opacity(model.labelDrag.carries(row.path, accountID: section.id) ? 0.45 : 1)
        .highPriorityGesture(drag(of: row, icon: icon))
        .rowMenu(
            .folder(subject), clicks: rightClicks,
            ringed: model.rowMenuRing == .folder(subject) || model.labelDrag.drop(in: section.id) == .into(row.path),
            cornerRadius: 6)
        .sidebarFolderAccessibility(model: model, subject: subject, label: row)
    }

    /// The drag that moves a label or changes its place.
    ///
    /// - Parameters:
    ///   - row: Its row.
    ///   - icon: The row's icon.
    /// - Returns: The gesture.
    private func drag(of row: LabelRow, icon: Icon) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                guard !isCancelled else {
                    return
                }
                model.dragLabel(row, icon: icon, to: value.location, in: dropArea)
                if isDragged, let event = NSApp.currentEvent, event.type == .leftMouseDragged {
                    anchor.view?.autoscroll(with: event)
                }
            }
            .onEnded { _ in
                if !isCancelled {
                    model.dropLabel()
                }
            }
    }

    /// The label rows and the header where they are on screen now.
    private var dropArea: LabelDropArea {
        let accountID: Int64 = section.id
        let (frames, visible): ([FolderMenuSubject: CGRect], CGRect) = rightClicks.frames { subject in
            if case .folder(let folder) = subject, folder.accountID == accountID {
                return folder
            }
            return nil
        }
        return LabelDropArea(
            rows: model.sidebar.folderRows(section).compactMap { row in
                let subject: FolderMenuSubject =
                    row.mailbox.map { .folder(accountID: accountID, mailboxID: $0.id) }
                    ?? .labelGroup(accountID: accountID, path: row.path)
                return frames[subject].map { LabelDropArea.Row(row: row, frame: $0) }
            },
            header: frames[.folderList(accountID: accountID)], visible: visible)
    }

    /// Take the keys while a row is dragged: Esc ends the drag.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the others do nothing meanwhile.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .close:
            isCancelled = true
            model.labelDrag.cancel()
        case .up, .down, .run:
            break
        }
        return true
    }

    /// One of the account's own mailboxes; outside Gmail its menu has "New
    /// Folder Inside…" too.
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: The item.
    private func item(_ mailbox: MailboxInfo) -> some View {
        let selection: SidebarSelection = .mailbox(id: mailbox.id)
        let subject: FolderMenuSubject = .role(accountID: section.id, mailboxID: mailbox.id)
        return SidebarItem(
            title: MailboxOrdering.sidebarTitle(of: mailbox),
            count: mailbox.unread,
            isSelected: model.sidebar.selection == selection,
            action: { choose(selection) },
            leading: { IconView(section.icon(of: mailbox)) }
        )
        .rowMenu(.folder(subject), clicks: rightClicks, ringed: model.rowMenuRing == .folder(subject), cornerRadius: 6)
        .sidebarFolderAccessibility(model: model, subject: subject)
    }
}
