import SwiftUI

/// What stands for an account wherever it is named, in a 16 pt box: its own
/// line icon at 14 pt (Figma "Account icon": lines text/secondary, facet
/// icon/facet) or, when one was chosen in Settings, its coloured shape at
/// 12 pt (Figma "Account shape"), never both.
public struct AccountIconView: View {
    /// Which account it stands for.
    private enum Target {
        /// The account at a sidebar position.
        case position(Int)
        /// The account with an id.
        case account(Int64)
    }

    /// The account.
    private let target: Target
    /// Every account's icon or shape.
    private let store: AccountIconStore

    /// Create the icon or shape of the account at a sidebar position.
    ///
    /// - Parameters:
    ///   - index: The account's position in the sidebar.
    ///   - store: Every account's icon or shape (the app's by default).
    @MainActor
    public init(index: Int, store: AccountIconStore = .shared) {
        self.target = .position(index)
        self.store = store
    }

    /// Create the icon or shape of an account.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - store: Every account's icon or shape (the app's by default).
    @MainActor
    public init(accountID: Int64, store: AccountIconStore = .shared) {
        self.target = .account(accountID)
        self.store = store
    }

    /// The icon or the shape in its box.
    public var body: some View {
        drawing
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }

    /// The icon or the shape.
    @ViewBuilder private var drawing: some View {
        switch mark {
        case .icon(let icon):
            IconView(icon, size: 14)
        case .shape(let shape):
            AccountShapeView(shape.kind, color: shape.color.color)
        }
    }

    /// What the account shows now.
    @MainActor
    private var mark: AccountMark {
        switch target {
        case .position(let index):
            return store.mark(at: index)
        case .account(let accountID):
            return store.mark(for: accountID)
        }
    }
}
