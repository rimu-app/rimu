import SwiftUI

/// The Figma "Account icon": the account's own line icon at 14 pt (lines
/// text/secondary, facet icon/facet) in a 16 pt box. It stands wherever an
/// account is named; the account's colour is not shown anywhere.
public struct AccountIconView: View {
    /// Which account the icon is for.
    private enum Target {
        /// The account at a sidebar position.
        case position(Int)
        /// The account with an id.
        case account(Int64)
    }

    /// The account.
    private let target: Target
    /// Every account's icon.
    private let store: AccountIconStore

    /// Create the icon of the account at a sidebar position.
    ///
    /// - Parameters:
    ///   - index: The account's position in the sidebar.
    ///   - store: Every account's icon (the app's by default).
    @MainActor
    public init(index: Int, store: AccountIconStore = .shared) {
        self.target = .position(index)
        self.store = store
    }

    /// Create the icon of an account.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - store: Every account's icon (the app's by default).
    @MainActor
    public init(accountID: Int64, store: AccountIconStore = .shared) {
        self.target = .account(accountID)
        self.store = store
    }

    /// The icon in its box.
    public var body: some View {
        IconView(icon, size: 14)
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }

    /// The account's icon now.
    @MainActor
    private var icon: Icon {
        switch target {
        case .position(let index):
            return store.icon(at: index)
        case .account(let accountID):
            return store.icon(for: accountID)
        }
    }
}
