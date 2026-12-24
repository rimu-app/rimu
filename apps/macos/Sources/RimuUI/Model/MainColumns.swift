import Foundation
import Observation

/// The main window's columns: whether the sidebar shows and how wide the
/// sidebar and the message list are, kept in the preference store so they
/// are as the user left them at the next launch.
@MainActor
@Observable
public final class MainColumns {
    /// Sidebar width limits; 232 is the design width.
    public nonisolated static let sidebarWidths: ClosedRange<CGFloat> = 200...320
    /// Message list width limits; 380 is the design width.
    public nonisolated static let listWidths: ClosedRange<CGFloat> = 280...560
    /// The sidebar's width until it is changed.
    nonisolated static let defaultSidebarWidth: CGFloat = 232
    /// The message list's width until it is changed.
    nonisolated static let defaultListWidth: CGFloat = 380

    /// Whether the sidebar is shown.
    public var showsSidebar: Bool {
        didSet { store.set(showsSidebar, forKey: Keys.showsSidebar) }
    }
    /// The sidebar's width; stored by `saveWidths()`, once a drag ends.
    public var sidebarWidth: CGFloat
    /// The message list's width; stored by `saveWidths()`, once a drag ends.
    public var listWidth: CGFloat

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
