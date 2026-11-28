import Foundation
import Observation
import ShideCore

/// Adding an account (or fixing its password), after the Figma "Onboarding" frames.
///
/// Steps: the welcome screen (Gmail, Outlook, other IMAP), then one form
/// with the account (name, address, password) beside the servers (guessed
/// from the address until the user edits them). "Connect" runs, in order and
/// off the main thread: `checkLogin`, the Keychain write, `addAccount`. Only
/// then does the app sync and start live updates (`onAdded`).
///
/// The password lives in `password` only while the form is being filled in;
/// it is cleared as soon as a connect attempt ends, successful or not, and is
/// never put in an error message, logged or written anywhere but the Keychain.
/// Sign-in with Google or Microsoft (OAuth) is not built: those buttons fill
/// in the provider's servers and ask for an app password.
@MainActor
@Observable
public final class OnboardingModel {
    /// Which screen shows.
    public enum Step: Equatable, Sendable {
        /// Provider choice.
        case welcome
        /// The account and server form.
        case form
    }

    /// The provider chosen on the welcome screen.
    public enum Provider: Equatable, Sendable {
        /// Gmail (app password).
        case gmail
        /// Outlook / Microsoft 365 (app password where the account allows it).
        case outlook
        /// Any IMAP account.
        case other
    }

    /// Where a connect attempt stands.
    public enum Phase: Equatable, Sendable {
        /// Being filled in.
        case editing
        /// `checkLogin` is running.
        case checking
        /// Saving the password and adding the account.
        case adding
        /// Done; the window closes.
        case added(accountID: Int64)
        /// The attempt failed.
        case failed(OnboardingError)
    }

    /// Which screen shows.
    public private(set) var step: Step
    /// The chosen provider.
    public private(set) var provider: Provider = .other
    /// The display name.
    public var name: String = ""
    /// The address (also the user name).
    public private(set) var email: String = ""
    /// The password, held only until the next connect attempt ends.
    public var password: String = ""
    /// IMAP host.
    public var imapHost: String = "" { didSet { if imapHost != oldValue { serversEdited = true } } }
    /// IMAP port (implicit TLS).
    public var imapPort: String = "993" { didSet { if imapPort != oldValue { serversEdited = true } } }
    /// SMTP host.
    public var smtpHost: String = "" { didSet { if smtpHost != oldValue { serversEdited = true } } }
    /// SMTP port (465 implicit TLS, else STARTTLS).
    public var smtpPort: String = "465" { didSet { if smtpPort != oldValue { serversEdited = true } } }
    /// Whether the user changed the servers (guesses no longer overwrite them).
    public private(set) var serversEdited: Bool = false
    /// Where the connect attempt stands.
    public private(set) var phase: Phase = .editing
    /// The account whose password is being fixed, if this is a fix rather than an addition.
    public let fixingAccountID: Int64?

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Where the password is stored.
    @ObservationIgnored private let passwords: PasswordStore
    /// Called after the account was added (or its password fixed), with its id.
    @ObservationIgnored var onAdded: (@MainActor (Int64) async -> Void)?
    /// The pending server guess; exposed so tests can await it.
    @ObservationIgnored public private(set) var guessTask: Task<Void, Never>?

    /// Start adding an account.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - passwords: Where the password is stored.
    public init(service: MailService, passwords: PasswordStore) {
        self.service = service
        self.passwords = passwords
        self.fixingAccountID = nil
        self.step = .welcome
    }

    /// Start fixing an account's password: the form, with its address fixed.
    ///
    /// - Parameters:
    ///   - account: The account.
    ///   - service: The mail core.
    ///   - passwords: Where the password is stored.
    public init(fixing account: AccountInfo, service: MailService, passwords: PasswordStore) {
        self.service = service
        self.passwords = passwords
        self.fixingAccountID = account.id
        self.step = .form
        self.name = account.displayName
        self.email = account.email
        updateGuess()
    }

    // MARK: Steps

    /// Choose a provider and show the form (servers guessed from the address).
    ///
    /// - Parameter provider: The provider.
    public func choose(_ provider: Provider) {
        self.provider = provider
        step = .form
        updateGuess()
    }

    /// Back to the welcome screen (not when fixing a password).
    public func back() {
        guard fixingAccountID == nil else {
            return
        }
        step = .welcome
        password = ""
        phase = .editing
    }

    /// Change the address; unedited servers follow the guess for its domain.
    ///
    /// - Parameter text: The new address.
    public func setEmail(_ text: String) {
        guard fixingAccountID == nil, text != email else {
            return
        }
        email = text
        if case .failed = phase {
            phase = .editing
        }
        updateGuess()
    }

    /// The text under the title: what was filled in and the provider's note.
    public var subtitle: String {
        let domain: String = email.split(separator: "@").last.map(String.init) ?? ""
        switch provider {
        case .gmail:
            return "Gmail needs an app password (Google Account › Security › App passwords). Sign-in with Google is not built yet."
        case .outlook:
            return "Use an app password if your account allows it. Sign-in with Microsoft is not built yet."
        case .other:
            if fixingAccountID != nil {
                return "The server refused the saved password. Enter it again."
            }
            return domain.isEmpty
                ? "Enter your address and we fill in what we can find. Check the rest."
                : "We filled in what we could find for \(domain). Check the rest."
        }
    }

    /// The title of the form.
    public var title: String {
        if fixingAccountID != nil {
            return "Sign in again"
        }
        switch provider {
        case .gmail:
            return "Gmail account"
        case .outlook:
            return "Outlook account"
        case .other:
            return "Other IMAP account"
        }
    }

    /// Why Connect is not possible yet, if it is not.
    public var connectBlocker: String? {
        if !AddressList.isValid(email.trimmingCharacters(in: .whitespaces)) {
            return "Enter your e-mail address."
        }
        if password.isEmpty {
            return "Enter the password."
        }
        if imapHost.trimmingCharacters(in: .whitespaces).isEmpty || smtpHost.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Enter the IMAP and SMTP servers."
        }
        if UInt16(imapPort) == nil || UInt16(smtpPort) == nil {
            return "Ports are numbers, such as 993 and 465."
        }
        return nil
    }

    /// Whether a connect attempt is running.
    public var isBusy: Bool {
        switch phase {
        case .checking, .adding:
            return true
        case .editing, .added, .failed:
            return false
        }
    }

    // MARK: Connect

    /// Check the login, store the password in the Keychain, add the account,
    /// then hand over to `onAdded` (first sync, live updates). Stops at the
    /// first failure; the password is cleared either way.
    ///
    /// - Returns: The account id on success.
    @discardableResult
    public func connect() async -> Int64? {
        guard !isBusy, connectBlocker == nil, let servers = servers else {
            return nil
        }
        let secret: String = password
        password = ""
        let address: String = email.trimmingCharacters(in: .whitespaces)
        let displayName: String = name.trimmingCharacters(in: .whitespaces)
        let service: MailService = self.service
        let passwords: PasswordStore = self.passwords
        phase = .checking
        do {
            try await Background.run { try service.checkLogin(servers: servers, email: address, password: secret) }
        } catch {
            phase = .failed(OnboardingError.classify(error))
            return nil
        }
        phase = .adding
        do {
            try await Background.run { try passwords.store(secret, for: address) }
        } catch {
            phase = .failed(.keychain(error.localizedDescription))
            return nil
        }
        let accountID: Int64
        do {
            accountID = try await Background.run {
                try service.addAccount(email: address, displayName: displayName, servers: servers)
            }
        } catch {
            phase = .failed(OnboardingError.classify(error))
            return nil
        }
        phase = .added(accountID: accountID)
        await onAdded?(accountID)
        return accountID
    }

    /// The servers from the form, or `nil` when a port is not a number.
    public var servers: ServerInfo? {
        guard let imap = UInt16(imapPort), let smtp = UInt16(smtpPort) else {
            return nil
        }
        return ServerInfo(
            imapHost: imapHost.trimmingCharacters(in: .whitespaces),
            imapPort: imap,
            smtpHost: smtpHost.trimmingCharacters(in: .whitespaces),
            smtpPort: smtp
        )
    }

    /// Guess the servers for the address off the main thread, unless the user edited them.
    private func updateGuess() {
        guard !serversEdited else {
            return
        }
        guessTask?.cancel()
        let address: String = providerAddress
        guard address.contains("@") else {
            return
        }
        let service: MailService = self.service
        guessTask = Task { @MainActor [weak self] in
            guard let guess = try? await Background.run({ service.guessServers(email: address) }),
                !Task.isCancelled, let self, !self.serversEdited
            else {
                return
            }
            self.imapHost = guess.imapHost
            self.imapPort = String(guess.imapPort)
            self.smtpHost = guess.smtpHost
            self.smtpPort = String(guess.smtpPort)
            self.serversEdited = false
        }
    }

    /// The address used for the guess: the typed one, or a provider sample
    /// before one is typed (so Gmail's servers show at once).
    private var providerAddress: String {
        if email.contains("@") {
            return email
        }
        switch provider {
        case .gmail:
            return "you@gmail.com"
        case .outlook:
            return "you@outlook.com"
        case .other:
            return email
        }
    }
}

/// Why adding an account failed, grouped by what the user can do.
public enum OnboardingError: Equatable, Sendable {
    /// The server refused the address or password.
    case login(String)
    /// A server could not be reached.
    case network(String)
    /// The Keychain refused to store the password; the account was not added.
    case keychain(String)
    /// Anything else.
    case other(String)

    /// Group an error from the core.
    ///
    /// - Parameter error: The error.
    /// - Returns: The group.
    static func classify(_ error: Error) -> OnboardingError {
        guard let shideError = error as? ShideError else {
            // Deliberate fallback: errors that are not the core's own.
            return .other(error.localizedDescription)
        }
        switch shideError {
        case .Login(let message):
            return .login(message)
        case .Network(let message):
            return .network(message)
        case .NotFound(let message), .Invalid(let message), .Storage(let message):
            return .other(message)
        }
    }

    /// The message shown under the form.
    public var text: String {
        switch self {
        case .login:
            return "The server refused the address or password. Check them (Gmail needs an app password)."
        case .network(let detail):
            return "Could not reach the server: \(detail). Check the server names, ports and your connection."
        case .keychain(let detail):
            return "\(detail) The account was not added."
        case .other(let detail):
            return "Could not add the account: \(detail)"
        }
    }
}
