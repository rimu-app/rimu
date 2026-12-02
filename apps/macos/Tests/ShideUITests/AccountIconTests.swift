import XCTest
@testable import ShideUI

/// Account icons: the picker's order, which icon a new account gets, and
/// where the choices are kept.
@MainActor
final class AccountIconTests: XCTestCase {
    /// The picker offers sixteen icons in the designed order, each one once.
    func testChoicesInPickerOrder() {
        XCTAssertEqual(
            AccountIcons.choices.map(\.rawValue),
            [
                "mail", "user", "briefcase", "home", "building", "cap", "code", "book",
                "heart", "globe", "cart", "bank", "flag", "bolt", "star", "key",
            ])
        XCTAssertEqual(Set(AccountIcons.choices).count, 16)
    }

    /// A new account gets the first icon no account has; mail when all are taken.
    func testFirstUnused() {
        XCTAssertEqual(AccountIcons.firstUnused(taken: []), .mail)
        XCTAssertEqual(AccountIcons.firstUnused(taken: [.mail, .user]), .briefcase)
        XCTAssertEqual(AccountIcons.firstUnused(taken: [.user, .briefcase]), .mail)
        XCTAssertEqual(AccountIcons.firstUnused(taken: Set(AccountIcons.choices)), .mail)
    }

    /// Accounts without an icon get one in sidebar order; chosen icons stay.
    func testAssignInSidebarOrder() {
        XCTAssertEqual(AccountIcons.assign(accounts: [7, 3, 9], stored: [:]), [7: .mail, 3: .user, 9: .briefcase])
        XCTAssertEqual(
            AccountIcons.assign(accounts: [7, 3, 9], stored: [3: .mail]), [7: .user, 3: .mail, 9: .briefcase],
            "a chosen icon is kept and not handed out again")
        XCTAssertEqual(
            AccountIcons.assign(accounts: [1], stored: [5: .mail]), [5: .mail, 1: .mail],
            "an account that is gone does not hold its icon")
        let many: [Int64] = Array(1...18)
        let assigned: [Int64: Icon] = AccountIcons.assign(accounts: many, stored: [:])
        XCTAssertEqual(many.prefix(16).map { assigned[$0] }, AccountIcons.choices)
        XCTAssertEqual(assigned[17], .mail)
        XCTAssertEqual(assigned[18], .mail)
    }

    /// Arrow keys move one cell along the row and stop at its ends.
    func testNeighbour() {
        XCTAssertEqual(AccountIcons.neighbour(of: .mail, step: 1), .user)
        XCTAssertEqual(AccountIcons.neighbour(of: .user, step: -1), .mail)
        XCTAssertEqual(AccountIcons.neighbour(of: .mail, step: -1), .mail)
        XCTAssertEqual(AccountIcons.neighbour(of: .key, step: 1), .key)
        XCTAssertEqual(AccountIcons.neighbour(of: .search, step: 1), .mail, "an icon outside the row starts at its first cell")
    }

    /// The store assigns on first sight, remembers a choice across launches
    /// and answers by account and by sidebar position.
    func testStoreAssignsChoosesAndRemembers() {
        let preferences: MemoryPreferences = MemoryPreferences()
        let store: AccountIconStore = AccountIconStore()
        store.use(preferences: preferences)
        store.sync(accounts: [4, 2])
        XCTAssertEqual(store.icon(for: 4), .mail)
        XCTAssertEqual(store.icon(for: 2), .user)
        XCTAssertEqual(store.icon(at: 1), .user)
        XCTAssertEqual(store.icon(at: 5), .mail, "no account there")
        XCTAssertEqual(store.icon(for: 99), .mail, "unknown account")

        store.choose(.heart, for: 4)
        XCTAssertEqual(store.icon(at: 0), .heart)

        let relaunched: AccountIconStore = AccountIconStore()
        relaunched.use(preferences: preferences)
        relaunched.sync(accounts: [4, 2, 8])
        XCTAssertEqual(relaunched.icon(for: 4), .heart)
        XCTAssertEqual(relaunched.icon(for: 2), .user)
        XCTAssertEqual(relaunched.icon(for: 8), .mail, "mail is free again")

        relaunched.choose(.search, for: 2)
        XCTAssertEqual(relaunched.icon(for: 2), .user, "only the picker's icons can be chosen")
    }

    /// A stored value that is not one of the picker's icons counts as no choice.
    func testUnreadableStoredValuesAreIgnored() {
        let preferences: MemoryPreferences = MemoryPreferences()
        preferences.set(["1": "search", "2": "nonsense", "x": "home", "3": "home"], forKey: AccountIconStore.key)
        let store: AccountIconStore = AccountIconStore()
        store.use(preferences: preferences)
        store.sync(accounts: [1, 2, 3])
        XCTAssertEqual(store.icon(for: 1), .mail)
        XCTAssertEqual(store.icon(for: 2), .user)
        XCTAssertEqual(store.icon(for: 3), .home)
    }

    /// Loading the sidebar gives every account an icon in the app's store.
    func testSidebarLoadAssignsIcons() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addAccount(id: 2, email: "work@example.com")
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        XCTAssertEqual(AccountIconStore.shared.icon(at: 0), .mail)
        XCTAssertEqual(AccountIconStore.shared.icon(at: 1), .user)
    }
}
