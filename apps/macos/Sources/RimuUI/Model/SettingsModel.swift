import Foundation
import RimuCore
import Observation

/// A pane of the Settings window, in sidebar order.
public enum SettingsPane: CaseIterable, Hashable, Sendable {
    /// General: the account for new mail, undo send, mail in Spotlight.
    case general
    /// Accounts: the list and the selected account's details.
    case accounts
    /// Rules: the mail rules of every account.
    case rules
    /// Templates: the texts written often, inserted while writing a message.
    case templates
    /// Shortcuts: the key table.
    case shortcuts
    /// Appearance: theme and list options.
    case appearance
    /// Reading: the email font, the text size, simplified emails.
    case reading
    /// Notifications: previews, dock badge, per account.
    case notifications
    /// Remote content: the senders whose remote content always loads.
    case remoteContent
    /// Translation: the language mail is translated into, the languages
    /// the user reads and the downloaded languages.
    case translation

    /// The sidebar label and pane title.
    public var title: String {
        switch self {
        case .general: return "General"
        case .accounts: return "Accounts"
        case .rules: return "Rules"
        case .templates: return "Templates"
        case .shortcuts: return "Shortcuts"
        case .appearance: return "Appearance"
        case .reading: return "Reading"
        case .notifications: return "Notifications"
        case .remoteContent: return "Remote content"
        case .translation: return "Translation"
        }
    }

    /// The sidebar icon.
    public var icon: Icon {
        switch self {
        case .general: return .settings
        case .accounts: return .mail
        case .rules: return .bolt
        case .templates: return .book
        case .shortcuts: return .keyboard
        case .appearance: return .sun
        case .reading: return .reader
        case .notifications: return .bell
        case .remoteContent: return .shield
        case .translation: return .globe
        }
    }

    /// The pane for a `RIMU_SNAPSHOT_SETTINGS` value.
    ///
    /// - Parameter snapshotName: A pane title in any case ("accounts", "remote content").
    public init?(snapshotName: String) {
        guard let pane = Self.allCases.first(where: { $0.title.lowercased() == snapshotName.lowercased() }) else {
            return nil
        }
        self = pane
    }
}

/// A pop-up menu of a Settings pane: General's three, the signature's
/// place in Accounts, Reading's two and Translation's three.
public enum GeneralMenu: Hashable, Sendable {
    /// "New mail from": the accounts.
    case newMailAccount
    /// "Undo send": Off and the delays.
    case undoSend
    /// "Show quoted messages": None, 1 level, 2 levels, All.
    case quotedMessages
    /// "In replies and forwards": where an account's signature goes.
    case signaturePosition(accountID: Int64)
    /// "Sign outgoing mail": Off, With PGP key, With S/MIME certificate.
    case signOutgoing(accountID: Int64)
    /// "Email font": System, New York and the installed families.
    case emailFont
    /// "Email text size": the sizes in points.
    case textSize
    /// "Translate to": the languages mail can be translated into.
    case translateTo
    /// "Add language": the languages not yet among the ones the user reads.
    case addReadLanguage
    /// "Add language" of "ALWAYS TRANSLATE": the languages not yet always translated.
    case addAlwaysLanguage
}

/// A change of an account's signature choices that failed: the Danger
/// banner in that account's details, until a change works.
public struct SignatureChoicesFailure: Equatable, Sendable {
    /// The account.
    public let accountID: Int64
    /// The choices that could not be stored (Retry stores them).
    public let choices: SignatureChoices
}

/// An open General pop-up menu.
public struct GeneralMenuState: Equatable, Sendable {
    /// Which menu.
    public let menu: GeneralMenu
    /// The highlighted row (arrows, pointer).
    public var highlighted: Int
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
    /// Whether the Settings window has the keyboard (`SettingsFrontTracker`).
    @ObservationIgnored var isInFront: Bool = false
    /// The selected pane.
    public private(set) var pane: SettingsPane = .accounts
    /// The account selected in the Accounts pane.
    public private(set) var selectedAccountID: Int64?
    /// What the Remove dialog asks, while it is open.
    public private(set) var removalRequest: RemovalRequest?
    /// The drafts Remove dialogs named: known until the removal worked or the
    /// user decided against it, whatever becomes of their windows.
    @ObservationIgnored var namedDrafts: NamedDrafts = NamedDrafts()
    /// The number of the question the Remove dialog asks: one cancelled and
    /// asked again is another one.
    @ObservationIgnored private(set) var removalQuestion: Int = 0
    /// The last removal that failed, shown as a banner until a removal works.
    public private(set) var removalFailure: RemovalFailure?
    /// The Add address dialog's fields, while it is open.
    public var addressForm: AddAddressForm?
    /// The open pop-up menu of the General or Accounts pane, if any.
    public private(set) var generalMenu: GeneralMenuState?
    /// The last change of an account's signature choices that failed.
    public var signatureChoicesFailure: SignatureChoicesFailure?

    /// Create the model (Accounts selected).
    public init() {}

    /// Select a pane.
    ///
    /// - Parameter pane: The pane.
    public func select(_ pane: SettingsPane) {
        self.pane = pane
        generalMenu = nil
    }

    /// Open a General pop-up menu with a row highlighted (replacing an open one).
    ///
    /// - Parameters:
    ///   - menu: Which menu.
    ///   - highlighted: The highlighted row, normally the current value's.
    public func openGeneralMenu(_ menu: GeneralMenu, highlighted: Int) {
        generalMenu = GeneralMenuState(menu: menu, highlighted: highlighted)
    }

    /// Close the open General pop-up menu (Esc, a click outside, a choice).
    public func closeGeneralMenu() {
        generalMenu = nil
    }

    /// Highlight a row of the open menu (the pointer is over it).
    ///
    /// - Parameter index: The row.
    public func highlightGeneralMenuRow(_ index: Int) {
        generalMenu?.highlighted = index
    }

    /// Move the highlight of the open menu with the arrow keys, stopping at the ends.
    ///
    /// - Parameters:
    ///   - delta: +1 for down, -1 for up.
    ///   - count: How many rows the menu has.
    public func moveGeneralMenuHighlight(by delta: Int, count: Int) {
        guard let menu = generalMenu, count > 0 else {
            return
        }
        generalMenu?.highlighted = min(max(menu.highlighted + delta, 0), count - 1)
    }

    /// Select an account in the Accounts pane.
    ///
    /// - Parameter accountID: The account.
    public func selectAccount(_ accountID: Int64?) {
        selectedAccountID = accountID
    }

    /// Open the Remove dialog ("Remove account…", `AppModel.askToRemove`),
    /// or change what an open one asks.
    ///
    /// - Parameters:
    ///   - request: What it asks.
    ///   - editors: The editors of the drafts it names.
    func askToRemove(_ request: RemovalRequest, naming editors: [ComposeModel] = []) {
        namedDrafts.name(editors, of: request.accountID)
        removalQuestion += 1
        removalRequest = request
    }

    /// Close the Remove dialog without removing (Cancel or Esc). An answer
    /// given before counts for nothing unless the core removes the account already.
    public func cancelRemoval() {
        // After a failure the banner's Retry still has to know the drafts.
        if let accountID = removalRequest?.accountID, removalFailure?.accountID != accountID {
            namedDrafts.forget(accountID)
        }
        removalRequest = nil
    }

    /// Record the outcome of a removal: its dialog closes; a failure shows its
    /// banner, a success clears it.
    ///
    /// - Parameters:
    ///   - failure: The failure, or `nil` when the account was removed.
    ///   - accountID: The account.
    func removalEnded(_ failure: RemovalFailure?, of accountID: Int64) {
        namedDrafts.removalEnded(accountID, isRemoved: failure == nil)
        if removalRequest?.accountID == accountID {
            removalRequest = nil
        }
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
