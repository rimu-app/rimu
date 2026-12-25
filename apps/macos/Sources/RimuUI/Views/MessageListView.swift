import AppKit
import RimuCore
import SwiftUI

/// The message list, after the Figma "Message list": bg/window, padding 4 top
/// and 8 at the sides, a right hairline, rows grouped under day headers
/// ("Today", "Yesterday", then month). Loads in windows as the user scrolls.
struct MessageListView: View {
    /// The main window model.
    let model: AppModel
    /// The window's focus, so clicking the list gives it the keyboard.
    var focus: FocusState<PaneFocus?>.Binding
    /// Finds the row under a right-click, for the list's menu.
    @State private var rightClicks: RowRightClicks = RowRightClicks()
    /// The row VoiceOver is on; it follows the list cursor.
    @AccessibilityFocusState private var spokenRow: ListItem?

    /// Rows, or the right empty or error state.
    var body: some View {
        VStack(spacing: 0) {
            if let error = model.list.loadError {
                errorBanner(error)
            }
            if let banner = model.heldMessagesBanner {
                StatusBanner(content: banner, icon: .draft) { Task { await model.showHeldMessages() } }
                    .padding(8)
            }
            content
        }
        .background(Palette.window)
        .background(RowRightClickArea(clicks: rightClicks))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Palette.borderSubtle).frame(width: 1)
        }
        .onAppear(perform: watchRightClicks)
    }

    /// Open the list's menu for a right-clicked row; a right-click on the
    /// open menu itself does nothing, and one anywhere else closes it.
    private func watchRightClicks() {
        let model: AppModel = self.model
        rightClicks.onRow = { subject, point, window in
            if let menu = model.rowMenu, RowMenu.frame(of: menu, in: window, scale: Metrics.factor).contains(point) {
                return
            }
            model.openRowMenu(subject, at: point)
        }
        rightClicks.onMiss = {
            model.closeRowMenu()
        }
    }

    /// The rows or an empty state.
    @ViewBuilder
    private var content: some View {
        let list: MessageListModel = model.list
        if model.sidebar.hasLoaded && model.sidebar.sections.isEmpty && model.sidebar.loadError == nil {
            VStack(spacing: 12) {
                EmptyStateView(icon: .user, title: "No accounts yet", message: "Add your first account to start.")
                    .frame(maxHeight: 140)
                RimuButton(title: "Add Account…", kind: .primary) {
                    Task { await model.perform(.addAccount) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if list.source == .outbox {
            OutboxListView(model: model, focus: focus, rightClicks: rightClicks)
        } else if list.rows.isEmpty && !list.isLoading && list.loadError == nil && localDrafts.isEmpty
            && model.sync.progress.banner == nil
        {
            emptyState
        } else {
            rows
        }
    }

    /// The scrolling rows, with the key hints fixed under them for search results.
    private var rows: some View {
        VStack(spacing: 0) {
            scrollingRows
            if model.list.isSearch && !model.list.rows.isEmpty {
                KeyHintsFooter()
                    .padding(.horizontal, 8)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(RowAccessibility.listLabel)
    }

    /// The scrolling rows under their group headers; the selection is kept in view.
    private var scrollingRows: some View {
        let showDots: Bool = model.sidebar.sections.count > 1
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let banner = model.sync.progress.combinedBanner {
                        FirstSyncBanner(progress: banner)
                            .padding(.top, 4)
                    }
                    if let trash = model.shownTrash, !model.list.rows.isEmpty {
                        EmptyTrashRow(model: model, scope: trash)
                    }
                    if !localDrafts.isEmpty {
                        groupHeader("Drafts on this Mac")
                        ForEach(localDrafts, id: \.id) { draft in
                            DraftRowView(draft: draft) {
                                let id: Int64 = draft.id
                                Task { await model.openSavedDraft(id) }
                            }
                        }
                    }
                    ForEach(MessageGroup.forList(model.list.rows, source: model.list.source, byDay: model.appearance.groupsByDay)) { group in
                        if let title = group.title {
                            if model.list.isSearch {
                                SearchGroupHeader(title: title)
                            } else {
                                groupHeader(title)
                            }
                        }
                        ForEach(group.rows, id: \.id) { row in
                            let expanded: Bool = model.list.isExpanded(row.id)
                            MessageRowView(
                                row: row,
                                isSelected: model.list.selection == .conversation(row.id),
                                selectionLook: MessageRowView.SelectionLook(
                                    isCursor: model.list.selection == .conversation(row.id), inSelection: model.list.multi.contains(row.id),
                                    selecting: !model.list.multi.isEmpty),
                                isSearchResult: model.list.isSearch,
                                outline: outline(isCursor: model.list.selection == .conversation(row.id)),
                                accountIndex: showDots ? accountIndex(of: row) : nil,
                                accountName: showDots ? accountName(of: row) : nil,
                                showsSnippet: model.appearance.showsSnippets,
                                isExpanded: model.list.hasChildren(row) ? expanded : nil,
                                onToggle: {
                                    let id: UInt64 = row.id
                                    Task { await model.toggleThread(id) }
                                },
                                avatar: avatar(of: row),
                                logos: model.logos
                            )
                            .environment(\.searchHighlight, row.meaningOnly ? nil : model.list.searchHighlight)
                            .rowMenu(.conversation(row.id), clicks: rightClicks, ringed: model.rowMenuRing == .conversation(row.id))
                            .id(row.id)
                            .onTapGesture {
                                focus.wrappedValue = .list
                                let id: UInt64 = row.id
                                // ⌘-click toggles the row in the selection, ⇧-click selects a range,
                                // ⌥-click opens a tab and the second click of a double-click a window.
                                let click: RowClick.Action = Self.currentClick()
                                Task { await model.rowClicked(id, click) }
                            }
                            .rowAccessibilityActions(
                                model: model, subject: .conversation(row.id),
                                isExpanded: model.list.hasChildren(row) ? expanded : nil
                            ) {
                                focus.wrappedValue = .list
                                let id: UInt64 = row.id
                                Task { await model.activateRow(.conversation(id)) }
                            }
                            .accessibilityFocused($spokenRow, equals: ListItem.conversation(row.id))
                            .onAppear {
                                Task { await model.rowAppeared(row.id) }
                            }
                            if expanded {
                                children(of: row)
                            }
                        }
                    }
                    if model.list.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(12)
                    }
                    if model.list.isSearch && model.sync.progress.isIncomplete {
                        incompleteNote
                    }
                }
                // Search results start 8 below the filter bar (Figma "Results" padding 8, with or without
                // group headings); mailbox lists 4 below the toolbar.
                .padding(.top, model.list.isSearch ? 8 : 4)
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.automatic)
            .focusable()
            .focusEffectDisabled()
            .focused(focus, equals: .list)
            // Up and Down are read by `KeyCommandMonitor` (`listArrowCommand`), so they work wherever the
            // keyboard is in the window; an `onKeyPress` here would only see them while the list has focus.
            .onChange(of: model.list.selection) { _, selection in
                switch selection {
                case .none:
                    return
                case .conversation(let id):
                    proxy.scrollTo(id)
                case .child:
                    proxy.scrollTo(selection)
                }
                // VoiceOver reads the row the cursor moved to; keyboard focus and scrolling are unchanged.
                spokenRow = selection
            }
        }
    }

    /// The child rows of an expanded conversation, oldest first; clicking one
    /// opens the conversation with that message expanded.
    ///
    /// - Parameter row: The conversation's list row.
    /// - Returns: The rows.
    private func children(of row: MessageRow) -> some View {
        let own: Set<String> = model.ownAddresses
        return ForEach(model.list.children(of: row.id), id: \.id) { message in
            ThreadChildRow(
                message: message,
                isDraft: message.mailboxId.flatMap { model.sidebar.mailbox(id: $0) }?.kind == .drafts,
                isSelected: model.list.selection == .child(row: row.id, message: message.id),
                ownAddresses: own,
                outline: outline(isCursor: model.list.selection == .child(row: row.id, message: message.id))
            )
            .rowMenu(
                .child(row: row.id, message: message.id), clicks: rightClicks,
                ringed: model.rowMenuRing == .child(row: row.id, message: message.id)
            )
            .id(ListItem.child(row: row.id, message: message.id))
            .onTapGesture {
                focus.wrappedValue = .list
                let rowID: UInt64 = row.id
                let messageID: UInt64 = message.id
                // A child row cannot be multi-selected: ⌘-click selects its conversation.
                let click: RowClick.Action = Self.currentClick()
                Task { await model.childClicked(row: rowID, message: messageID, click) }
            }
            .rowAccessibilityActions(model: model, subject: .child(row: row.id, message: message.id)) {
                focus.wrappedValue = .list
                let rowID: UInt64 = row.id
                let messageID: UInt64 = message.id
                Task { await model.activateRow(.child(row: rowID, message: messageID)) }
            }
            .accessibilityFocused($spokenRow, equals: ListItem.child(row: row.id, message: message.id))
        }
    }

    /// A row's outline (`RowLook.outline`): the list counts as focused while
    /// the window's keys reach it (`AppModel.listHasKeyboard`: the window is
    /// key and no text field is edited, wherever SwiftUI's focus is) and no
    /// menu or popover of the window is open (a menu takes the keys while it shows).
    ///
    /// - Parameter isCursor: Whether the row is the current row.
    /// - Returns: The outline, or `nil` for none.
    private func outline(isCursor: Bool) -> RowLook.Outline? {
        RowLook.outline(
            isCursor: isCursor,
            listFocused: DevSnapshot.listFocusOverride ?? (model.listHasKeyboard && !model.suspendsWindowShortcuts),
            increasedContrast: DisplayContrast.shared.isIncreased)
    }

    /// What the click being handled does, from the mouse event's click count
    /// and the modifier keys held.
    ///
    /// - Returns: The row click action.
    private static func currentClick() -> RowClick.Action {
        RowClick.action(clickCount: NSApp.currentEvent?.clickCount ?? 1, modifiers: NSEvent.modifierFlags)
    }

    /// Saved local drafts, shown first when the Drafts smart mailbox is selected.
    private var localDrafts: [DraftEntry] {
        model.sidebar.selection == .smart(.drafts) ? model.drafts : []
    }

    /// The Figma group header: Section style, padding 12 top, 6 bottom, 12
    /// left, all growing with the text size like the rows.
    ///
    /// - Parameter title: "Today", "Yesterday" or a month.
    /// - Returns: The header.
    private func groupHeader(_ title: String) -> some View {
        Text(title)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .frame(height: Metrics.scaled(14))
            .padding(.top, Metrics.scaled(12))
            .padding(.bottom, Metrics.scaled(6))
            .padding(.leading, Metrics.scaled(12))
            .accessibilityAddTraits(.isHeader)
    }

    /// The avatar of a conversation row: its sender, while sender avatars
    /// are on. Search results keep their own row without one (the "Search
    /// result" frame has none).
    ///
    /// - Parameter row: The list row.
    /// - Returns: The sender, or `nil` for no avatar.
    private func avatar(of row: MessageRow) -> AvatarSender? {
        guard model.appearance.showsSenderAvatars, !model.list.isSearch else {
            return nil
        }
        let own: Bool = row.fromEmail.map { model.ownAddresses.contains($0.lowercased()) } ?? false
        return AvatarSender(name: row.fromName, email: row.fromEmail, isOwn: own, proof: SenderLogoStore.Proof(row))
    }

    /// The sidebar position of the account owning a row's mailbox.
    ///
    /// - Parameter row: The message.
    /// - Returns: The index, or `nil` when unknown.
    private func accountIndex(of row: MessageRow) -> Int? {
        guard let mailboxID = row.mailboxId else {
            return nil
        }
        return model.sidebar.sections.firstIndex { $0.mailboxes.contains { $0.id == mailboxID } }
    }

    /// The name of the account owning a row's mailbox, which VoiceOver
    /// reads where the row shows the account's icon.
    ///
    /// - Parameter row: The message.
    /// - Returns: The name, or `nil` when unknown.
    private func accountName(of row: MessageRow) -> String? {
        accountIndex(of: row).map { model.sidebar.sections[$0].name }
    }

    /// The empty mailbox or no-results state.
    @ViewBuilder
    private var emptyState: some View {
        switch model.list.source {
        case .none:
            EmptyStateView(icon: .inbox, title: "No mailbox selected")
        case .outbox:
            OutboxEmptyText()
        case .mailbox, .mailboxes, .smart:
            if model.list.filters.isEmpty {
                EmptyStateView(icon: .inbox, title: "Nothing here", message: "This mailbox is empty.")
            } else {
                EmptyStateView(icon: .check, title: QuickFilter.emptyTitle(model.list.filters))
            }
        case .search(let query, _):
            EmptyStateView(
                icon: .search,
                title: "No results",
                message: model.sync.progress.isIncomplete
                    ? "Nothing matches “\(query)” yet. \(Self.incompleteText)"
                    : "Nothing matches “\(query)”. Press Esc to go back."
            )
        }
    }

    /// Shown under search results while any account is still downloading.
    static let incompleteText: String = "Still downloading: results may be incomplete."

    /// The quiet note under search results during a download.
    private var incompleteNote: some View {
        HStack(spacing: 6) {
            IconView(.refresh, size: Metrics.scaled(12), color: Palette.textTertiary)
            Text(Self.incompleteText)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
    }

    /// A one-line error above the rows.
    ///
    /// - Parameter message: The error text.
    /// - Returns: The banner.
    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            IconView(.alert, size: Metrics.scaled(16), color: Palette.danger)
            Text(message)
                .lineLimit(2)
        }
        .font(Typography.callout)
        .foregroundStyle(Palette.danger)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.inset)
    }
}

/// Consecutive rows sharing a day group label, or all rows under no header
/// when grouping by day is off (Settings › Appearance).
struct MessageGroup: Identifiable {
    /// The label ("Today", "Yesterday", "November 2026"), or `nil` for no header.
    let title: String?
    /// The rows, in list order.
    let rows: [MessageRow]
    /// Stable id: the first row's id (labels can repeat in search results).
    let id: UInt64

    /// Split rows into runs with the same group label, or keep them in one
    /// group without a header. A conversation back from a snooze is grouped
    /// by the day it came back, not by its last message's day.
    ///
    /// - Parameters:
    ///   - rows: The list rows.
    ///   - now: The current time.
    ///   - byDay: Whether to group under day headers.
    /// - Returns: The groups in order.
    static func group(_ rows: [MessageRow], now: Date = Date(), byDay: Bool = true) -> [MessageGroup] {
        guard byDay else {
            return rows.first.map { [MessageGroup(title: nil, rows: rows, id: $0.id)] } ?? []
        }
        var groups: [MessageGroup] = []
        var currentTitle: String?
        var current: [MessageRow] = []
        for row in rows {
            // A conversation back from a snooze sits at the top, under the day it came back.
            let title: String = MessageFormatting.groupLabel(row.returnedAt ?? row.date, now: now)
            if title != currentTitle, let currentTitle, let first = current.first {
                groups.append(MessageGroup(title: currentTitle, rows: current, id: first.id))
                current = []
            }
            currentTitle = title
            current.append(row)
        }
        if let currentTitle, let first = current.first {
            groups.append(MessageGroup(title: currentTitle, rows: current, id: first.id))
        }
        return groups
    }
}
