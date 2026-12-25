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
    ///   - icon: The chosen icon, or `nil` when a shape is chosen instead.
    ///   - step: Cells to move; negative moves left.
    /// - Returns: The icon there; the first cell without a chosen icon in the row.
    public static func neighbour(of icon: Icon?, step: Int) -> Icon {
        AccountPickerRow.neighbour(of: icon, in: choices, step: step)
    }
}

/// Every account's icon, and the shape some accounts show in its place,
/// app-wide, kept in the preference store (`UserDefaults` in the app, memory
/// in tests): the icons under `accounts.icons` as account id to icon name,
/// the shapes under `accounts.shapes` as account id to "circle.blue".
///
/// Every account keeps an icon, also while it shows a shape, and a shape is
/// only ever chosen by the user. The two keys are separate so that a version
/// without shapes still reads the icons.
///
/// One shared instance, like `ActiveTheme`: the icon or shape is drawn in every
/// window (main, Settings, compose, Activity, popovers), and each
/// `AccountIconView` reads it here, so a choice in Settings repaints them
/// all. The sidebar model reports the accounts in order after every load.
@MainActor
@Observable
public final class AccountIconStore {
    /// The app's instance.
    public static let shared: AccountIconStore = AccountIconStore()
    /// The preference key of the icons.
    static let key: String = "accounts.icons"
    /// The preference key of the shapes.
    static let shapesKey: String = "accounts.shapes"

    /// The icon of each account seen so far.
    public private(set) var icons: [Int64: Icon] = [:]
    /// The shape of each account that shows one in place of its icon.
    public private(set) var shapes: [Int64: AccountShape] = [:]
    /// The account ids in sidebar order.
    public private(set) var order: [Int64] = []
    /// Where the icons and shapes are kept.
    @ObservationIgnored private var preferences: PreferenceStore = MemoryPreferences()

    /// Create a store that keeps its icons and shapes in memory until `use` is called.
    public init() {}

    /// Keep the icons and shapes in a preference store from now on, and read what it has.
    ///
    /// - Parameter preferences: The store.
    public func use(preferences: PreferenceStore) {
        self.preferences = preferences
        order = []
        icons = Self.load(from: preferences)
        shapes = Self.loadShapes(from: preferences)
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

    /// Choose an account's icon and save it at once; a shape it had goes.
    ///
    /// - Parameters:
    ///   - icon: One of the picker's icons; any other is ignored.
    ///   - accountID: The account.
    public func choose(_ icon: Icon, for accountID: Int64) {
        guard AccountIcons.choices.contains(icon) else {
            return
        }
        if icons[accountID] != icon {
            icons[accountID] = icon
            save()
        }
        if shapes[accountID] != nil {
            shapes[accountID] = nil
            saveShapes()
        }
    }

    /// Show a shape in place of an account's icon and save it at once. An
    /// account that has a shape keeps its colour; one without gets the first
    /// colour no other account uses (see `AccountShapes.firstUnusedColor`;
    /// accounts that are not in the sidebar do not count).
    ///
    /// - Parameters:
    ///   - kind: The shape.
    ///   - accountID: The account.
    public func choose(_ kind: AccountShapeKind, for accountID: Int64) {
        let others: [Int64] = order.filter { $0 != accountID }
        let color: AccountShapeColor =
            shapes[accountID]?.color
            ?? AccountShapes.firstUnusedColor(taken: Set(others.compactMap { shapes[$0]?.color }))
        setShape(AccountShape(kind: kind, color: color), for: accountID)
    }

    /// Choose the colour of an account's shape and save it at once.
    ///
    /// - Parameters:
    ///   - color: The colour.
    ///   - accountID: The account; ignored when it shows its icon.
    public func choose(_ color: AccountShapeColor, for accountID: Int64) {
        guard let shape = shapes[accountID] else {
            return
        }
        setShape(AccountShape(kind: shape.kind, color: color), for: accountID)
    }

    /// What stands for an account: its shape, or its icon when it has none.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The shape or the icon.
    public func mark(for accountID: Int64) -> AccountMark {
        shapes[accountID].map(AccountMark.shape) ?? .icon(icon(for: accountID))
    }

    /// What stands for the account at a sidebar position.
    ///
    /// - Parameter index: The position.
    /// - Returns: The shape or the icon; mail when there is no account there.
    public func mark(at index: Int) -> AccountMark {
        guard order.indices.contains(index) else {
            return .icon(.mail)
        }
        return mark(for: order[index])
    }

    /// An account's icon, also while it shows a shape.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: Its icon; mail for an account not seen yet.
    public func icon(for accountID: Int64) -> Icon {
        icons[accountID] ?? .mail
    }

    /// The icon of the account at a sidebar position, also while it shows a shape.
    ///
    /// - Parameter index: The position.
    /// - Returns: Its icon; mail when there is no account there.
    public func icon(at index: Int) -> Icon {
        guard order.indices.contains(index) else {
            return .mail
        }
        return icon(for: order[index])
    }

    /// Set an account's shape, saving it when it changed.
    ///
    /// - Parameters:
    ///   - shape: The shape.
    ///   - accountID: The account.
    private func setShape(_ shape: AccountShape, for accountID: Int64) {
        guard shapes[accountID] != shape else {
            return
        }
        shapes[accountID] = shape
        saveShapes()
    }

    /// Write the shapes to the preference store.
    private func saveShapes() {
        var names: [String: String] = [:]
        for (account, shape) in shapes {
            names[String(account)] = shape.storedName
        }
        preferences.set(names, forKey: Self.shapesKey)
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

    /// Read the shapes from a preference store, skipping entries that are
    /// not an account id with a known shape and colour.
    ///
    /// - Parameter preferences: The store.
    /// - Returns: The shapes by account id.
    private static func loadShapes(from preferences: PreferenceStore) -> [Int64: AccountShape] {
        guard let names = preferences.object(forKey: shapesKey) as? [String: Any] else {
            return [:]
        }
        var shapes: [Int64: AccountShape] = [:]
        for (account, name) in names {
            guard let id = Int64(account), let shape = (name as? String).flatMap(AccountShape.init(storedName:)) else {
                continue
            }
            shapes[id] = shape
        }
        return shapes
    }
}
