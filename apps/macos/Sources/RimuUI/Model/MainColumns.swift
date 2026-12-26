import Combine
import Foundation
import Observation

/// The main window's columns: whether the sidebar shows and how wide the
/// sidebar and the message list are, kept in the preference store so they
/// are as the user left them at the next launch. In a small window the
/// sidebar has no column: it opens over the list for a moment, and the
/// user's choice for a wider window stays as it is.
@MainActor
@Observable
public final class MainColumns {
    /// Sidebar width limits; 232 is the design width.
    public nonisolated static let sidebarWidths: ClosedRange<CGFloat> = 200...320
    /// Message list width limits; 380 is the design width.
    public nonisolated static let listWidths: ClosedRange<CGFloat> = 280...560
    /// The window width below which the sidebar has no column of its own, at
    /// the Default text size.
    public nonisolated static let sidebarNeeds: CGFloat = 1100
    /// The narrowest reading pane the list leaves room for, at the Default
    /// text size: its padding, the message's actions and a readable line.
    nonisolated static let readerNeeds: CGFloat = 380
    /// The sidebar's width until it is changed.
    nonisolated static let defaultSidebarWidth: CGFloat = 232
    /// The message list's width until it is changed.
    nonisolated static let defaultListWidth: CGFloat = 380

    /// Whether the sidebar is shown in a window wide enough for its column.
    public var showsSidebar: Bool {
        didSet { store.set(showsSidebar, forKey: Keys.showsSidebar) }
    }
    /// The sidebar's width; stored by `saveWidths()`, once a drag ends.
    public var sidebarWidth: CGFloat
    /// The message list's width; stored by `saveWidths()`, once a drag ends.
    public var listWidth: CGFloat

    /// The width the window offers its columns.
    private var windowWidth: CGFloat = .infinity
    /// Whether the sidebar was opened over the list of a small window; never stored.
    private var isSidebarOpenOverList: Bool = false

    /// Whether the window is too small for the sidebar's column at the
    /// active text size.
    public var isSmallWindow: Bool {
        windowWidth < Self.sidebarNeeds(textFactor: Metrics.factor)
    }

    /// Whether the sidebar is open over the list of a small window.
    public var showsSidebarOverList: Bool {
        isSidebarOpenOverList && isSmallWindow
    }

    /// Whether the sidebar has its column beside the list.
    public var showsSidebarColumn: Bool {
        showsSidebar && !isSmallWindow
    }

    /// The widths the message list can be dragged to in the window as it is:
    /// `listWidths`, less what the reading pane needs.
    public var listLimits: ClosedRange<CGFloat> {
        let room: CGFloat = windowWidth - (showsSidebarColumn ? sidebarWidth : 0) - Metrics.scaled(Self.readerNeeds)
        return Self.listWidths.lowerBound...min(max(room, Self.listWidths.lowerBound), Self.listWidths.upperBound)
    }

    /// The width the message list is drawn at: the user's, or less where the
    /// reading pane would not be usable. The user's comes back with the room.
    public var shownListWidth: CGFloat {
        min(listWidth, listLimits.upperBound)
    }

    /// Whether the window has room for titles under icons: one with a
    /// sidebar column's room, whose reading pane is wide enough. A mail tab
    /// goes by the mailbox tab's pane, so titles do not come and go with tabs.
    public var fitsIconTitles: Bool {
        let pane: CGFloat = windowWidth - (showsSidebarColumn ? sidebarWidth : 0) - shownListWidth
        return !isSmallWindow && IconTitles.fit(paneWidth: pane)
    }

    /// Where the columns are kept.
    @ObservationIgnored private let store: PreferenceStore
    /// Hears of a new text size, which can give the sidebar its column back.
    @ObservationIgnored private var textSizeChanges: AnyCancellable?

    /// The preference keys.
    enum Keys {
        /// Whether the sidebar is shown.
        static let showsSidebar: String = "mainWindow.showsSidebar"
        /// The sidebar's width in points.
        static let sidebarWidth: String = "mainWindow.sidebarWidth"
        /// The message list's width in points.
        static let listWidth: String = "mainWindow.listWidth"
    }

    /// Read the columns (the sidebar shown and the design's widths when
    /// unset; stored widths are brought within the limits).
    ///
    /// - Parameter store: Where they are kept.
    public init(store: PreferenceStore) {
        self.store = store
        showsSidebar = store.object(forKey: Keys.showsSidebar) as? Bool ?? true
        sidebarWidth = Self.width(store.object(forKey: Keys.sidebarWidth), in: Self.sidebarWidths) ?? Self.defaultSidebarWidth
        listWidth = Self.width(store.object(forKey: Keys.listWidth), in: Self.listWidths) ?? Self.defaultListWidth
        textSizeChanges = NotificationCenter.default.publisher(for: TextScale.didChangeNotification).sink { [weak self] _ in
            // Posted by `TextScale.apply`, on the main actor.
            MainActor.assumeIsolated { self?.textSizeChanged() }
        }
    }

    /// The text size changed: a sidebar open over the list closes for good
    /// when the window is no longer too small for the sidebar's column.
    private func textSizeChanged() {
        if !isSmallWindow {
            isSidebarOpenOverList = false
        }
    }

    /// The window width below which the sidebar gives up its column at a
    /// text size. The columns hold the same at every size, but what the
    /// reading pane holds grows with the text, so the pane's share of the
    /// designed width grows too; a smaller text size asks for no less.
    ///
    /// - Parameter textFactor: The text size's factor.
    /// - Returns: The width; `sidebarNeeds` at Default.
    nonisolated static func sidebarNeeds(textFactor: CGFloat) -> CGFloat {
        let columns: CGFloat = defaultSidebarWidth + defaultListWidth
        return max(sidebarNeeds, columns + TextScale.scaled(sidebarNeeds - columns, by: textFactor))
    }

    /// The window was opened or resized: where it is too small the sidebar
    /// gives up its column; one open over the list closes when the window
    /// has room again.
    ///
    /// - Parameter width: The width the window offers, not the width its content takes.
    public func windowResized(to width: CGFloat) {
        let wasSmall: Bool = isSmallWindow
        windowWidth = width
        if isSmallWindow != wasSmall {
            isSidebarOpenOverList = false
        }
    }

    /// The sidebar button: show or hide the sidebar, also for the next
    /// launch, or in a small window open or close it over the list.
    public func toggleSidebar() {
        if isSmallWindow {
            isSidebarOpenOverList.toggle()
        } else {
            showsSidebar.toggle()
        }
    }

    /// Show the sidebar where it is hidden (a row in it is being named).
    public func revealSidebar() {
        if isSmallWindow {
            isSidebarOpenOverList = true
        } else if !showsSidebar {
            showsSidebar = true
        }
    }

    /// Close the sidebar open over the list.
    ///
    /// - Returns: Whether it was open.
    @discardableResult
    public func closeSidebarOverList() -> Bool {
        guard showsSidebarOverList else {
            return false
        }
        isSidebarOpenOverList = false
        return true
    }

    /// Store both widths (a column's drag ended).
    public func saveWidths() {
        store.set(Double(sidebarWidth), forKey: Keys.sidebarWidth)
        store.set(Double(listWidth), forKey: Keys.listWidth)
    }

    /// A stored width.
    ///
    /// - Parameters:
    ///   - value: The stored object, if any.
    ///   - limits: The column's limits.
    /// - Returns: The width within the limits, or `nil` when the object is no width.
    private static func width(_ value: Any?, in limits: ClosedRange<CGFloat>) -> CGFloat? {
        guard let width = (value as? NSNumber)?.doubleValue, width.isFinite else {
            return nil
        }
        return min(max(CGFloat(width), limits.lowerBound), limits.upperBound)
    }
}
