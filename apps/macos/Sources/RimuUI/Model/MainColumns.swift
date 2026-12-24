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
    /// The window width below which the sidebar has no column of its own.
    public nonisolated static let sidebarNeeds: CGFloat = 1100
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

    /// Whether the window is too small for the sidebar's column.
    public private(set) var isSmallWindow: Bool = false
    /// Whether the sidebar was opened over the list of a small window; never stored.
    public private(set) var showsSidebarOverList: Bool = false

    /// Whether the sidebar has its column beside the list.
    public var showsSidebarColumn: Bool {
        showsSidebar && !isSmallWindow
    }

    /// Where the columns are kept.
    @ObservationIgnored private let store: PreferenceStore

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
    }

    /// The window was opened or resized: below `sidebarNeeds` the sidebar
    /// gives up its column; one open over the list closes when the window
    /// has room again.
    ///
    /// - Parameter width: The window's width.
    public func windowResized(to width: CGFloat) {
        let small: Bool = width < Self.sidebarNeeds
        guard small != isSmallWindow else {
            return
        }
        isSmallWindow = small
        showsSidebarOverList = false
    }

    /// The sidebar button: show or hide the sidebar, also for the next
    /// launch, or in a small window open or close it over the list.
    public func toggleSidebar() {
        if isSmallWindow {
            showsSidebarOverList.toggle()
        } else {
            showsSidebar.toggle()
        }
    }

    /// Show the sidebar where it is hidden (a row in it is being named).
    public func revealSidebar() {
        if isSmallWindow {
            showsSidebarOverList = true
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
        showsSidebarOverList = false
        return true
    }

    /// Store both widths (a column's drag ended).
    public func saveWidths() {
        store.set(Double(sidebarWidth), forKey: Keys.sidebarWidth)
        store.set(Double(listWidth), forKey: Keys.listWidth)
    }

    /// The store for a run of the app: a snapshot run
    /// (`RIMU_SNAPSHOT_DIR`) has one of its own in memory, so its pictures
    /// show the design's columns and the user's stay as they are.
    ///
    /// - Parameters:
    ///   - preferences: The app's preferences.
    ///   - environment: The process environment.
    /// - Returns: `preferences`, or an empty store in a snapshot run.
    static func preferences(
        _ preferences: PreferenceStore, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> PreferenceStore {
        environment["RIMU_SNAPSHOT_DIR"].map { !$0.isEmpty } ?? false ? MemoryPreferences() : preferences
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
