import Foundation
import Observation

/// A pane of the Settings window, in sidebar order.
public enum SettingsPane: CaseIterable, Hashable, Sendable {
    /// Accounts: the list and the selected account's details.
    case accounts
    /// Shortcuts: the key table.
    case shortcuts
    /// Appearance: theme and list options.
    case appearance
    /// Notifications: previews, dock badge, per account.
    case notifications
    /// Content policy: listed, not built.
    case contentPolicy

    /// The sidebar label and pane title.
    public var title: String {
        switch self {
        case .accounts: return "Accounts"
        case .shortcuts: return "Shortcuts"
        case .appearance: return "Appearance"
        case .notifications: return "Notifications"
        case .contentPolicy: return "Content policy"
        }
    }

    /// The sidebar icon.
    public var icon: Icon {
        switch self {
        case .accounts: return .mail
        case .shortcuts: return .keyboard
        case .appearance: return .sun
        case .notifications: return .bell
        case .contentPolicy: return .shield
        }
    }

    /// Whether the pane is built (Content policy shows "Later").
    public var isSelectable: Bool {
        switch self {
        case .accounts, .shortcuts, .appearance, .notifications:
            return true
        case .contentPolicy:
            return false
        }
    }

    /// The pane for a `SHIDE_SNAPSHOT_SETTINGS` value.
    ///
    /// - Parameter snapshotName: "accounts", "shortcuts", "appearance" or "notifications".
    public init?(snapshotName: String) {
        guard let pane = Self.allCases.first(where: { $0.isSelectable && $0.title.lowercased() == snapshotName.lowercased() }) else {
            return nil
        }
        self = pane
    }
}

/// A removal that failed: the Danger banner at the top of Accounts.
public struct RemovalFailure: Equatable, Sendable {
    /// The account.
    public let accountID: Int64
    /// Its name.
    public let name: String

    /// "Couldn't remove <Account>", "Nothing was changed.", "Retry".
    public var banner: BannerContent {
        BannerContent(kind: .danger, title: "Couldn't remove \(name)", detail: "Nothing was changed.", action: "Retry")
    }
}

/// The wording of the Remove account dialog.
public enum RemoveAccountText {
    /// "Remove <Account>?".
    ///
    /// - Parameter name: The account's name.
    /// - Returns: The title.
    public static func title(name: String) -> String {
        "Remove \(name)?"
    }

    /// The dialog's body.
    public static let body: String = "Its mail and drafts are deleted from this Mac. Nothing changes on the server."
}

/// What the Settings window shows: the selected pane and, in Accounts, the selected account.
@MainActor
@Observable
public final class SettingsModel {
    /// The selected pane.
    public private(set) var pane: SettingsPane = .accounts
    /// The account selected in the Accounts pane.
    public private(set) var selectedAccountID: Int64?
    /// The account the Remove dialog asks about, while it is open.
    public private(set) var removalCandidate: Int64?
    /// The last removal that failed, shown as a banner until a removal works.
    public private(set) var removalFailure: RemovalFailure?

    /// Create the model (Accounts selected).
    public init() {}

    /// Select a pane; panes that are not built are ignored.
    ///
    /// - Parameter pane: The pane.
    public func select(_ pane: SettingsPane) {
        guard pane.isSelectable else {
            return
        }
        self.pane = pane
    }

    /// Select an account in the Accounts pane.
    ///
    /// - Parameter accountID: The account.
    public func selectAccount(_ accountID: Int64?) {
        selectedAccountID = accountID
    }

    /// Open the Remove dialog for an account ("Remove account…").
    ///
    /// - Parameter accountID: The account.
    public func askToRemove(_ accountID: Int64) {
        removalCandidate = accountID
    }

    /// Close the Remove dialog without removing (Cancel or Esc).
    public func cancelRemoval() {
        removalCandidate = nil
    }

    /// Record the outcome of a removal: the dialog closes; a failure shows its
    /// banner, a success clears it.
    ///
    /// - Parameter failure: The failure, or `nil` when the account was removed.
    func removalEnded(_ failure: RemovalFailure?) {
        removalCandidate = nil
        removalFailure = failure
    }

    /// Keep the account selection valid: the first account when none (or a
    /// removed one) is selected, nothing without accounts.
    ///
    /// - Parameter accounts: The accounts, in order.
    public func validate(accounts: [Int64]) {
        if let selectedAccountID, accounts.contains(selectedAccountID) {
            return
        }
        selectedAccountID = accounts.first
    }
}
