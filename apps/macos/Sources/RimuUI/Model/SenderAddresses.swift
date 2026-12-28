import Foundation
import RimuCore

/// The addresses an account can send from: its own address first, then the
/// aliases added by hand, exactly one of them the default.
public enum SenderAddresses {
    /// An account's addresses; an account the core lists none for sends from its own.
    ///
    /// - Parameter account: The account.
    /// - Returns: The addresses, the own one first.
    public static func all(of account: AccountInfo) -> [SenderAddressInfo] {
        guard !account.addresses.isEmpty else {
            return [SenderAddressInfo(email: account.email, displayName: account.displayName, isMain: true, isDefault: true)]
        }
        return account.addresses
    }

    /// The account's default address.
    ///
    /// - Parameter account: The account.
    /// - Returns: The default (the own address when none is marked).
    public static func defaultAddress(of account: AccountInfo) -> SenderAddressInfo {
        let addresses: [SenderAddressInfo] = all(of: account)
        return addresses.first(where: \.isDefault) ?? addresses[0]
    }

    /// Whether two addresses are one mailbox, as the core compares them
    /// when it picks the sender and the certificate (`sameMailbox` of the
    /// core): a domain is the same in its own letters and in Punycode, an
    /// ASCII local part is compared without case, and a local part with a
    /// letter outside ASCII exactly, so `Rémi@` and `rémi@` are two
    /// addresses.
    ///
    /// - Parameters:
    ///   - one: An address.
    ///   - other: Another.
    /// - Returns: `true` when mail from either goes out from the same mailbox.
    public static func same(_ one: String, _ other: String) -> Bool {
        exact(one, other) || sameMailbox(one: one, other: other)
    }

    /// What identifies an address among the rows of a list: its bytes,
    /// so two addresses that differ only in how an accented letter is
    /// typed are two rows (as strings, SwiftUI would take them for one).
    ///
    /// - Parameter email: The address.
    /// - Returns: The identity.
    public static func identity(of email: String) -> String {
        Data(email.utf8).base64EncodedString()
    }

    /// Whether two addresses are the same text, byte for byte. Swift's
    /// own `==` takes an accented letter typed as one character and the
    /// same letter typed as a letter with a combining accent for equal;
    /// the core, and mail servers, take them for two addresses.
    ///
    /// - Parameters:
    ///   - one: An address.
    ///   - other: Another.
    /// - Returns: `true` when their UTF-8 bytes are the same.
    public static func exact(_ one: String, _ other: String) -> Bool {
        one.utf8.elementsEqual(other.utf8)
    }

    /// One of the account's addresses by email, or the default: the
    /// address the core sends from for that choice (`Store::sender_for`).
    ///
    /// - Parameters:
    ///   - email: The chosen address, or `nil` for the default.
    ///   - account: The account.
    /// - Returns: The address.
    public static func address(_ email: String?, of account: AccountInfo) -> SenderAddressInfo {
        // The address stored exactly as chosen first, then its mailbox in
        // another spelling, as the store resolves a sender.
        let addresses: [SenderAddressInfo] = all(of: account)
        guard let email,
            let found = addresses.first(where: { exact($0.email, email) }) ?? addresses.first(where: { same($0.email, email) })
        else {
            return defaultAddress(of: account)
        }
        return found
    }

    /// Every address of every account: mail from them is the user's own.
    ///
    /// - Parameter accounts: The accounts.
    /// - Returns: The addresses.
    public static func own(_ accounts: [AccountInfo]) -> OwnAddresses {
        OwnAddresses(accounts.flatMap { account in [account.email] + account.addresses.map(\.email) })
    }

    /// "Name <address>", or the address alone without a name.
    ///
    /// - Parameter address: The address.
    /// - Returns: The text.
    public static func fromText(_ address: SenderAddressInfo) -> String {
        address.displayName.isEmpty ? address.email : "\(address.displayName) <\(address.email)>"
    }
}

/// The user's own addresses, asked as mailboxes (`SenderAddresses.same`).
public struct OwnAddresses: Sendable, ExpressibleByArrayLiteral {
    /// The addresses as the accounts have them.
    private let addresses: [String]

    /// Create the list.
    ///
    /// - Parameter addresses: The addresses.
    public init(_ addresses: [String]) {
        self.addresses = addresses
    }

    /// Create the list from a literal.
    ///
    /// - Parameter elements: The addresses.
    public init(arrayLiteral elements: String...) {
        self.init(elements)
    }

    /// Whether an address is one of the user's, in any spelling of its mailbox.
    ///
    /// - Parameter email: The address, as mail has it.
    /// - Returns: `true` when it is.
    public func contains(_ email: String) -> Bool {
        addresses.contains { SenderAddresses.same($0, email) }
    }
}

/// One address row of the compose From menu.
public struct FromMenuItem: Equatable, Identifiable, Sendable {
    /// The account.
    public let accountID: Int64
    /// The address.
    public let email: String
    /// Its display name.
    public let displayName: String
    /// Whether the draft sends from it now (the check).
    public let isCurrent: Bool

    /// Identifies the row by account and the address's bytes, so two
    /// addresses that differ only in how an accented letter is typed are
    /// two rows.
    public var id: String {
        "\(accountID)|\(SenderAddresses.identity(of: email))"
    }
}

/// One account's group in the From menu: its header and its addresses.
public struct FromMenuSection: Equatable, Identifiable, Sendable {
    /// The account.
    public let accountID: Int64
    /// Its position in the sidebar (picks its icon).
    public let index: Int
    /// Its name (the header).
    public let name: String
    /// Its addresses.
    public let items: [FromMenuItem]

    /// Identifies the section by its account.
    public var id: Int64 {
        accountID
    }
}

/// The compose From menu (Figma 147:14688): every account's addresses
/// grouped under the account (the draft's account first, then the others in
/// sidebar order, as the frame shows), the current one checked, one
/// highlighted row that Up and Down move.
public struct FromMenu: Equatable, Sendable {
    /// The groups, in account order.
    public let sections: [FromMenuSection]
    /// The highlighted row's position in `items`.
    public private(set) var highlightedIndex: Int

    /// Build the menu.
    ///
    /// - Parameters:
    ///   - accounts: The accounts, in sidebar order (their positions pick the icons).
    ///   - currentAccount: The draft's account.
    ///   - currentEmail: The address it sends from now.
    public init(accounts: [AccountInfo], currentAccount: Int64, currentEmail: String) {
        let ordered: [(offset: Int, element: AccountInfo)] = accounts.enumerated()
            .filter { $0.element.id == currentAccount } + accounts.enumerated().filter { $0.element.id != currentAccount }
        sections = ordered.map { index, account in
            // The one address the draft sends from: exactly one row is checked.
            let current: String? =
                account.id == currentAccount ? SenderAddresses.address(currentEmail, of: account).email : nil
            return FromMenuSection(
                accountID: account.id, index: index, name: AccountText.name(of: account),
                items: SenderAddresses.all(of: account).map { address in
                    FromMenuItem(
                        accountID: account.id, email: address.email, displayName: address.displayName,
                        isCurrent: current.map { SenderAddresses.exact(address.email, $0) } ?? false)
                })
        }
        let flat: [FromMenuItem] = sections.flatMap(\.items)
        highlightedIndex = flat.firstIndex(where: \.isCurrent) ?? 0
    }

    /// The rows top to bottom.
    public var items: [FromMenuItem] {
        sections.flatMap(\.items)
    }

    /// The highlighted row, if any.
    public var highlighted: FromMenuItem? {
        let all: [FromMenuItem] = items
        return all.indices.contains(highlightedIndex) ? all[highlightedIndex] : nil
    }

    /// Move the highlight (Up is -1, Down is +1); it stops at the ends.
    ///
    /// - Parameter delta: Rows to move.
    public mutating func move(_ delta: Int) {
        let count: Int = items.count
        guard count > 0 else {
            return
        }
        highlightedIndex = min(max(highlightedIndex + delta, 0), count - 1)
    }

    /// Highlight a row (the pointer is over it).
    ///
    /// - Parameter item: The row.
    public mutating func highlight(_ item: FromMenuItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            highlightedIndex = index
        }
    }

    /// The number of addresses across accounts (one in all: no menu).
    ///
    /// - Parameter accounts: The accounts.
    /// - Returns: The count.
    public static func addressCount(_ accounts: [AccountInfo]) -> Int {
        accounts.reduce(0) { $0 + SenderAddresses.all(of: $1).count }
    }
}

/// A link on an address row in Settings › Accounts (shown under the pointer).
public enum AddressAction: Equatable, Sendable {
    /// "Make default".
    case makeDefault
    /// "Remove".
    case remove

    /// The link's text.
    public var title: String {
        switch self {
        case .makeDefault:
            return "Make default"
        case .remove:
            return "Remove"
        }
    }

    /// The links of a row: none for the default (it shows "Default"), only
    /// "Make default" for the account's own address, else both.
    ///
    /// - Parameter address: The row's address.
    /// - Returns: The links, in order.
    public static func actions(for address: SenderAddressInfo) -> [AddressAction] {
        if address.isDefault {
            return []
        }
        return address.isMain ? [.makeDefault] : [.makeDefault, .remove]
    }
}

/// The Add address dialog's fields (Figma 147:15096). Values are one line
/// (`FormText`); Add is possible with a valid address not already listed.
public struct AddAddressForm: Equatable, Sendable {
    /// Identifies this opening of the dialog.
    let id: UUID = UUID()
    /// The account the address is added to.
    public let accountID: Int64
    /// The account's name (the title).
    public let accountName: String
    /// The address, as typed.
    public private(set) var email: String = ""
    /// The display name, prefilled with the account's.
    public private(set) var name: String
    /// Whether the address is being added: the form does not change meanwhile.
    var isAdding: Bool = false

    /// Start the form.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - name: The prefilled display name.
    public init(accountID: Int64, accountName: String, name: String) {
        self.accountID = accountID
        self.accountName = accountName
        self.name = name
    }

    /// "Add address to <Account>".
    public var title: String {
        "Add address to \(accountName)"
    }

    /// Change the address (cleaned to one line), unless it is being added.
    ///
    /// - Parameter text: The new text.
    public mutating func setEmail(_ text: String) {
        if !isAdding {
            email = FormText.oneLine(text)
        }
    }

    /// Change the display name (cleaned to one line), unless it is being added.
    ///
    /// - Parameter text: The new text.
    public mutating func setName(_ text: String) {
        if !isAdding {
            name = FormText.oneLine(text)
        }
    }

    /// Whether Add is enabled: a valid address that is not already listed
    /// (as the same mailbox, `SenderAddresses.same`: `rémi@` can be added
    /// beside `Rémi@`, the same address with its domain spelled the other
    /// way cannot).
    ///
    /// - Parameter existing: The account's addresses.
    /// - Returns: `true` when the address can be added.
    public func canAdd(existing: [SenderAddressInfo]) -> Bool {
        let address: String = FormText.used(email)
        guard AddressList.isValid(address) else {
            return false
        }
        return !existing.contains { SenderAddresses.same($0.email, address) }
    }
}
