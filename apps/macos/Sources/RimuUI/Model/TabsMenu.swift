import CoreGraphics
import Foundation

/// One row of the All tabs menu (Figma 130:10456): the tab's icon, title,
/// Cmd-number keycap (if it has one) and whether it is the shown tab.
public struct TabsMenuRow: Equatable, Identifiable, Sendable {
    /// The row's position: 0 for the mailbox tab, then the mail tabs in order.
    public let id: Int
    /// The tab's icon (the mailbox's icon for tab 1, mail for mail tabs).
    public let icon: Icon
    /// The tab's title.
    public let title: String
    /// "⌘1"…"⌘8", "⌘9" on the last tab, or `nil`.
    public let key: String?
    /// Whether it is the shown tab.
    public let isActive: Bool
}

/// The menu's size: rows 34.5 high inside 6 pt padding; it grows with its
/// rows up to twelve, then the list scrolls.
public enum TabsMenuLayout {
    /// The menu's width.
    public static let width: CGFloat = 340
    /// A Palette row's height (8 + 18.5 keycap + 8).
    public static let rowHeight: CGFloat = 34.5
    /// The padding around the rows.
    public static let padding: CGFloat = 6
    /// Rows shown before the list scrolls.
    public static let maxVisibleRows: Int = 12

    /// The menu's width at a text size's factor (`width` at 1).
    ///
    /// - Parameter scale: The text size's factor.
    /// - Returns: The width.
    public static func width(scale: CGFloat) -> CGFloat {
        TextScale.scaled(width, by: scale)
    }

    /// A row's height at a text size's factor (`rowHeight` at 1): the
    /// keycap grows with the text, its 8 pt padding does not.
    ///
    /// - Parameter scale: The text size's factor.
    /// - Returns: The height.
    public static func rowHeight(scale: CGFloat) -> CGFloat {
        scale == 1 ? rowHeight : 2 * 8 + TextScale.scaled(18.5, by: scale)
    }

    /// The menu's height for a number of rows.
    ///
    /// - Parameters:
    ///   - rows: The rows.
    ///   - scale: The text size's factor (1 at Default); the padding keeps its size.
    /// - Returns: The height, padding included.
    public static func height(rows: Int, scale: CGFloat = 1) -> CGFloat {
        CGFloat(min(rows, maxVisibleRows)) * rowHeight(scale: scale) + 2 * padding
    }

    /// Whether the list scrolls.
    ///
    /// - Parameter rows: The rows.
    /// - Returns: `true` past twelve rows.
    public static func scrolls(rows: Int) -> Bool {
        rows > maxVisibleRows
    }
}

extension AppModel {
    /// The All tabs menu's rows, in tab order.
    public var tabsMenuRows: [TabsMenuRow] {
        let mailbox: TabsMenuRow = TabsMenuRow(
            id: 0, icon: mailboxTabIcon, title: mailboxTabTitle, key: "⌘1", isActive: tabs.active == nil)
        let mail: [TabsMenuRow] = tabs.tabs.enumerated().map { index, tab in
            TabsMenuRow(
                id: index + 1, icon: .mail, title: tab.title, key: tabs.shortcutNumber(of: tab).map { "⌘\($0)" },
                isActive: tabs.active === tab)
        }
        return [mailbox] + mail
    }

    /// Whether the main window's single-key shortcuts are off: while any
    /// menu or popover of the main window is open (`WindowOverlay`: they
    /// take the keys, and a key meant for one must never act on the
    /// conversation behind it), while a saved search or a folder is
    /// being named in the sidebar (Return and Esc are the field's), while
    /// recipients of a reply are dragged (Esc puts them back), and while a question or a window is about to come in front.
    public var suspendsWindowShortcuts: Bool {
        isCovered || isDraggingRecipients || isAboutToBeCovered(mainWindow)
    }

    /// Whether something that takes the keys is open over the main window.
    var isCovered: Bool {
        WindowOverlay.allCases.contains { $0.isOpen(in: self) } || savedSearches.edit != nil || folderEdit.edit != nil
    }
}

/// The menus and popovers that open over the main window. While one is
/// open the window's own shortcuts are off (`AppModel.suspendsWindowShortcuts`).
/// A new overlay of the main window belongs here.
public enum WindowOverlay: CaseIterable, Sendable {
    /// The command palette.
    case palette
    /// The All tabs menu.
    case tabsMenu
    /// The Move and Label pickers.
    case movePicker
    /// The search results' Sort menu.
    case sortMenu
    /// A right-click menu.
    case rowMenu
    /// The Snooze menu and its "Pick Date and Time" popover.
    case snoozePicker
    /// The reader's trackers popover.
    case trackersPopover
    /// The reader's "why was this blocked" popover.
    case whyPopover
    /// The reader's remote content popover (an always-loaded sender's).
    case remoteContentPopover
    /// The reader's Unsubscribe popover.
    case unsubscribePopover
    /// The reader's translation menu.
    case translationMenu
    /// The "Change" menu of the reader's invitation card.
    case inviteMenu
    /// The "More" menu of a message in the reader or in the mail tab in front.
    case messageMenu
    /// The "Delete the folder …?" confirmation over the dimmed window.
    case folderDeleteDialog
    /// The confirmation before mail is deleted for good, asked in the main window.
    case deletionDialog
    /// The question about a draft that is not saved at a quit.
    case quitDialog

    /// Whether the overlay is open.
    ///
    /// - Parameter model: The app model.
    /// - Returns: Whether it is on screen.
    @MainActor
    public func isOpen(in model: AppModel) -> Bool {
        switch self {
        case .palette:
            return model.palette.isOpen
        case .tabsMenu:
            return model.tabs.isMenuOpen
        case .movePicker:
            return model.movePicker != nil
        case .sortMenu:
            return model.sortMenu != nil
        case .rowMenu:
            return model.rowMenu != nil
        case .snoozePicker:
            return model.snoozePicker != nil
        case .trackersPopover:
            return model.reader.trackersPopover != nil
        case .whyPopover:
            return model.reader.whyPopover != nil
        case .remoteContentPopover:
            return model.reader.remoteContentPopover != nil
        case .unsubscribePopover:
            return model.reader.unsubscribePopover != nil
        case .translationMenu:
            return model.reader.translationMenu != nil
        case .inviteMenu:
            return model.reader.inviteMenu != nil
        case .messageMenu:
            return Self.readers(of: model).contains { $0.messageMenu != nil }
        case .folderDeleteDialog:
            return model.folderDelete != nil
        case .deletionDialog:
            return model.deletionRequest(in: model.mainWindow) != nil
        case .quitDialog:
            return model.quitQuestion.question != nil
        }
    }

    /// The conversations the main window can show: the mailbox tab's and the mail tab's in front.
    ///
    /// - Parameter model: The app model.
    /// - Returns: Their readers.
    @MainActor
    private static func readers(of model: AppModel) -> [ReaderModel] {
        [model.reader] + (model.tabs.active.map { [$0.reader] } ?? [])
    }

    /// Whether it is a question, which only its own answer or its window's closing ends.
    var isQuestion: Bool {
        switch self {
        case .folderDeleteDialog, .deletionDialog, .quitDialog:
            return true
        case .palette, .tabsMenu, .movePicker, .sortMenu, .rowMenu, .snoozePicker, .trackersPopover, .whyPopover,
            .remoteContentPopover, .unsubscribePopover, .translationMenu, .inviteMenu, .messageMenu:
            return false
        }
    }

    /// Close the overlay without choosing anything in it.
    ///
    /// - Parameter model: The app model.
    @MainActor
    func close(in model: AppModel) {
        guard isOpen(in: model) else {
            return
        }
        switch self {
        case .palette:
            model.palette.close()
        case .tabsMenu:
            model.tabs.closeMenu()
        case .movePicker:
            model.closeMovePicker()
        case .sortMenu:
            model.closeSortMenu()
        case .rowMenu:
            model.closeRowMenu()
        case .snoozePicker:
            model.closeSnoozePicker()
        case .trackersPopover:
            model.reader.closeTrackers()
        case .whyPopover:
            model.reader.closeWhy()
        case .remoteContentPopover:
            model.reader.closeRemoteContent()
        case .unsubscribePopover:
            model.reader.closeUnsubscribe()
        case .translationMenu:
            model.reader.closeTranslationMenu()
        case .inviteMenu:
            model.reader.closeInviteMenu()
        case .messageMenu:
            Self.readers(of: model).forEach { $0.closeMessageMenu() }
        case .folderDeleteDialog:
            model.cancelFolderDelete()
        case .deletionDialog:
            model.cancelDeletion(in: model.mainWindow)
        case .quitDialog:
            model.quitQuestion.answer(.cancel)
        }
    }
}
