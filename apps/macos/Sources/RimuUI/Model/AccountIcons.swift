import Foundation
import Observation

/// The rules for account icons (Figma "Account icon"): which icons the
/// picker offers and which one an account gets when none was chosen.
public enum AccountIcons {
    /// The picker's icons, in its order.
    public static let choices: [Icon] = [
        .mail, .user, .briefcase, .home, .building, .cap, .code, .book,
        .heart, .globe, .cart, .bank, .flag, .bolt, .star, .key,
    ]

    /// The icon for an account that has none: the first in the picker's
    /// order that no account uses, or mail when every icon is used.
    ///
    /// - Parameter taken: The icons the other accounts use.
    /// - Returns: The icon.
    public static func firstUnused(taken: Set<Icon>) -> Icon {
        choices.first { !taken.contains($0) } ?? .mail
    }

    /// Give every account an icon: chosen icons stay, the others get the
    /// first unused one, in sidebar order. Icons of accounts that are not in
    /// the list are kept but do not count as used.
    ///
    /// - Parameters:
    ///   - accounts: The account ids in sidebar order.
    ///   - stored: The icons known so far, by account id.
    /// - Returns: `stored` with an icon for every account in `accounts`.
    public static func assign(accounts: [Int64], stored: [Int64: Icon]) -> [Int64: Icon] {
        var result: [Int64: Icon] = stored
        var taken: Set<Icon> = Set(accounts.compactMap { stored[$0] })
        for account in accounts where result[account] == nil {
            let icon: Icon = firstUnused(taken: taken)
            result[account] = icon
            taken.insert(icon)
        }
        return result
    }

    /// The icon one or more cells along the picker's row, stopping at its ends.
    ///
    /// - Parameters:
    ///   - icon: The chosen icon.
    ///   - step: Cells to move; negative moves left.
    /// - Returns: The icon there; the first cell for an icon outside the row.
    public static func neighbour(of icon: Icon, step: Int) -> Icon {
        guard let index = choices.firstIndex(of: icon) else {
            return choices[0]
        }
        return choices[min(max(index + step, 0), choices.count - 1)]
    }
}

/// Every account's icon, app-wide, kept in the preference store
/// (`UserDefaults` in the app, memory in tests) under `accounts.icons` as
/// account id to icon name.
///
/// One shared instance, like `ActiveTheme`: the icon is drawn in every
/// window (main, Settings, compose, Activity, popovers), and each
/// `AccountIconView` reads it here, so a choice in Settings repaints them
/// all. The sidebar model reports the accounts in order after every load.
@MainActor
@Observable
public final class AccountIconStore {
    /// The app's instance.
    public static let shared: AccountIconStore = AccountIconStore()
    /// The preference key.
    static let key: String = "accounts.icons"

    /// The icon of each account seen so far.
    public private(set) var icons: [Int64: Icon] = [:]
    /// The account ids in sidebar order.
    public private(set) var order: [Int64] = []
    /// Where the icons are kept.
    @ObservationIgnored private var preferences: PreferenceStore = MemoryPreferences()

    /// Create a store that keeps its icons in memory until `use` is called.
    public init() {}

    /// Keep the icons in a preference store from now on, and read what it has.
    ///
    /// - Parameter preferences: The store.
    public func use(preferences: PreferenceStore) {
        self.preferences = preferences
        order = []
        icons = Self.load(from: preferences)
    }

    /// Take the accounts in sidebar order and give an icon to each one that
    /// has none (see `AccountIcons.assign`).
    ///
    /// - Parameter accounts: The account ids in sidebar order.
    public func sync(accounts: [Int64]) {
        if order != accounts {
            order = accounts
        }
        let assigned: [Int64: Icon] = AccountIcons.assign(accounts: accounts, stored: icons)
        if assigned != icons {
            icons = assigned
            save()
        }
    }

    /// Choose an account's icon and save it at once.
    ///
    /// - Parameters:
    ///   - icon: One of the picker's icons; any other is ignored.
    ///   - accountID: The account.
    public func choose(_ icon: Icon, for accountID: Int64) {
        guard AccountIcons.choices.contains(icon), icons[accountID] != icon else {
            return
        }
        icons[accountID] = icon
        save()
    }

    /// An account's icon.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: Its icon; mail for an account not seen yet.
    public func icon(for accountID: Int64) -> Icon {
        icons[accountID] ?? .mail
    }

    /// The icon of the account at a sidebar position.
    ///
    /// - Parameter index: The position.
    /// - Returns: Its icon; mail when there is no account there.
    public func icon(at index: Int) -> Icon {
        guard order.indices.contains(index) else {
            return .mail
        }
        return icon(for: order[index])
    }

    /// Write the icons to the preference store.
    private func save() {
        var names: [String: String] = [:]
        for (account, icon) in icons {
            names[String(account)] = icon.rawValue
        }
        preferences.set(names, forKey: Self.key)
    }

    /// Read the icons from a preference store, skipping entries that are not
    /// an account id with one of the picker's icons.
    ///
    /// - Parameter preferences: The store.
    /// - Returns: The icons by account id.
    private static func load(from preferences: PreferenceStore) -> [Int64: Icon] {
        guard let names = preferences.object(forKey: key) as? [String: String] else {
            return [:]
        }
        var icons: [Int64: Icon] = [:]
        for (account, name) in names {
            guard let id = Int64(account), let icon = Icon(rawValue: name), AccountIcons.choices.contains(icon) else {
                continue
            }
            icons[id] = icon
        }
        return icons
    }
}
