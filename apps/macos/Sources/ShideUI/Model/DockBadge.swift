import AppKit
import ShideCore

/// Shows a number on the dock tile.
@MainActor
public protocol DockBadge: AnyObject {
    /// Set the badge text, or hide it with `nil`.
    ///
    /// - Parameter label: The text.
    func setBadge(_ label: String?)
}

/// The app's dock tile.
@MainActor
public final class AppDockBadge: DockBadge {
    /// Create the badge.
    public init() {}

    /// Set `NSApp.dockTile.badgeLabel`.
    ///
    /// - Parameter label: The text, or `nil` to hide it.
    public func setBadge(_ label: String?) {
        NSApp.dockTile.badgeLabel = label
    }
}

/// A badge that shows nothing (tests and previews).
@MainActor
public final class NoDockBadge: DockBadge {
    /// Create the badge.
    public init() {}

    /// Ignore the label.
    ///
    /// - Parameter label: Unused.
    public func setBadge(_ label: String?) {}
}

/// Decides the dock badge: the unread count of All inboxes, hidden at zero
/// or when turned off, "999+" above 999. Only changes reach the dock.
@MainActor
public final class BadgeController {
    /// The dock.
    private let dock: DockBadge
    /// The label last set, to skip repeats.
    public private(set) var label: String?
    /// Whether anything was set yet.
    private var hasSet: Bool = false

    /// Create a controller.
    ///
    /// - Parameter dock: The dock.
    public init(dock: DockBadge) {
        self.dock = dock
    }

    /// Update from the smart mailboxes' counts.
    ///
    /// - Parameters:
    ///   - smart: The smart mailboxes with counts.
    ///   - enabled: Whether the badge is turned on.
    public func update(smart: [SmartMailboxInfo], enabled: Bool) {
        let unread: UInt32 = smart.first { $0.kind == .allInboxes }?.unread ?? 0
        let next: String? = enabled ? Self.label(for: unread) : nil
        guard !hasSet || next != label else {
            return
        }
        hasSet = true
        label = next
        dock.setBadge(next)
    }

    /// The badge text for an unread count.
    ///
    /// - Parameter unread: The count.
    /// - Returns: `nil` at zero, the number, or "999+".
    public static func label(for unread: UInt32) -> String? {
        switch unread {
        case 0:
            return nil
        case 1...999:
            return String(unread)
        default:
            return "999+"
        }
    }
}
