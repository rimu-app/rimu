import Foundation
import Observation
import ShideCore

/// Adding an account (or fixing its sign-in), after the Figma "Onboarding" frames.
///
/// Steps: the welcome screen (Gmail, Outlook, other IMAP), then either the
/// Google step (address and name, then "Continue with Google" in the
/// browser) or the form with the account (name, address, password) beside
/// the servers (guessed from the address until the user edits them).
/// Both paths run, in order and off the main thread: `checkLogin`, the
/// Keychain write, `addAccount` (with the sign-in method). Only then does the
/// app sync and start live updates (`onAdded`). Google sign-in comes first
/// on its path and yields a refresh token, which is treated exactly like a
/// password.
///
/// The password lives in `password` only while the form is being filled in,
/// and a refresh token only in local variables of one attempt; both are
/// cleared as soon as an attempt ends, successful or not, and are never put
/// in an error message, logged or written anywhere but the Keychain. When
/// this build has no Google client, the Gmail button falls back to the
/// app-password form and says so. Microsoft sign-in is not built: Outlook
/// uses an app password.
@MainActor
@Observable
public final class OnboardingModel {
    /// Which screen shows.
    public enum Step: Equatable, Sendable {
        /// Provider choice.
        case welcome
        /// The account and server form (passwords).
        case form
        /// Address and name, then sign in with Google in the browser.
        case google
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
        /// Waiting for the user to finish signing in in the browser.
        case waitingForBrowser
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
    /// The display name (one line: pasted line breaks are removed).
    public var name: String = "" {
        didSet {
            // Assign only when it differs: an `@Observable` property's observer runs on every assignment.
            let cleaned: String = FormText.oneLine(name)
            if cleaned != name { name = cleaned }
        }
    }
    /// The address.
    public private(set) var email: String = ""
    /// The user name to sign in with: the address until the user edits it.
    public private(set) var username: String = ""
    /// Whether the user changed the user name (it no longer follows the address).
    public private(set) var usernameEdited: Bool = false
    /// The password, held only until the next connect attempt ends. One
    /// line; a pasted value is trimmed at both ends (`FormText.password`).
    public var password: String = "" {
        didSet {
            let cleaned: String = FormText.password(password, previous: oldValue)
            if cleaned != password { password = cleaned }
        }
    }
    /// IMAP host (one line).
    public var imapHost: String = "" {
        didSet {
            let cleaned: String = FormText.oneLine(imapHost)
            if cleaned != imapHost { imapHost = cleaned } else if imapHost != oldValue { serversEdited = true }
        }
    }
    /// IMAP port (implicit TLS; digits only).
    public var imapPort: String = "993" {
        didSet {
            let cleaned: String = FormText.digits(imapPort)
            if cleaned != imapPort { imapPort = cleaned } else if imapPort != oldValue { serversEdited = true }
        }
    }
    /// SMTP host (one line).
    public var smtpHost: String = "" {
        didSet {
            let cleaned: String = FormText.oneLine(smtpHost)
            if cleaned != smtpHost { smtpHost = cleaned } else if smtpHost != oldValue { serversEdited = true }
        }
    }
    /// SMTP port (465 implicit TLS, else STARTTLS; digits only).
    public var smtpPort: String = "465" {
        didSet {
            let cleaned: String = FormText.digits(smtpPort)
            if cleaned != smtpPort { smtpPort = cleaned } else if smtpPort != oldValue { serversEdited = true }
        }
    }
    /// Whether the user changed the servers (guesses no longer overwrite them).
    public private(set) var serversEdited: Bool = false
    /// Where the connect attempt stands.
    public internal(set) var phase: Phase = .editing
    /// The account whose sign-in is being fixed, if this is a fix rather than an addition.
    public let fixingAccountID: Int64?
    /// Whether this build can sign in with Google; `nil` until known.
    public private(set) var googleAvailable: Bool?

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Where the password is stored.
    @ObservationIgnored private let secrets: SecretStore
    /// Called after the account was added (or its password fixed), with its id.
    @ObservationIgnored var onAdded: (@MainActor (Int64) async -> Void)?
    /// How long the last successful sign-in check took (the Activity log's "Signed in").
    @ObservationIgnored public private(set) var checkDuration: Duration?
    /// The pending server guess; exposed so tests can await it.
    @ObservationIgnored public private(set) var guessTask: Task<Void, Never>?
    /// The pending availability check; exposed so tests can await it.
    @ObservationIgnored public private(set) var availabilityTask: Task<Void, Never>?
    /// Opens the Google sign-in page in the browser.
    @ObservationIgnored let opener: UrlOpener
    /// Identifies the running Google sign-in; a late result of a cancelled one is ignored.
    @ObservationIgnored var signInAttempt: UUID?
    /// The mail core, for the Google extension.
    @ObservationIgnored var mailService: MailService { service }
    /// The secret store, for the Google extension.
    @ObservationIgnored var secretStore: SecretStore { secrets }

    /// Start adding an account.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - secrets: Where the secret is stored.
    ///   - opener: Opens the Google sign-in page in the browser.
    public init(service: MailService, secrets: SecretStore, opener: UrlOpener) {
        self.service = service
        self.secrets = secrets
        self.opener = opener
        self.fixingAccountID = nil
        self.step = .welcome
        checkGoogleAvailability()
    }

    /// Start fixing an account's sign-in, with its address fixed: the Google
    /// step for a Google account, the password form otherwise.
    ///
    /// - Parameters:
    ///   - account: The account.
    ///   - service: The mail core.
    ///   - secrets: Where the secret is stored.
    ///   - opener: Opens the Google sign-in page in the browser.
    public init(fixing account: AccountInfo, service: MailService, secrets: SecretStore, opener: UrlOpener) {
        self.service = service
        self.secrets = secrets
        self.opener = opener
        self.fixingAccountID = account.id
        self.name = account.displayName
        self.email = account.email
        let login: String = account.username.isEmpty ? account.email : account.username
        self.username = login
        self.usernameEdited = login != account.email
        switch account.auth {
        case .google:
            self.step = .google
            self.provider = .gmail
        case .password:
            self.step = .form
        }
        updateGuess()
        checkGoogleAvailability()
    }

    // MARK: Steps

    /// Choose a provider and show the form (servers guessed from the address).
    ///
    /// - Parameter provider: The provider.
    public func choose(_ provider: Provider) {
        self.provider = provider
        switch provider {
        case .gmail:
            step = googleAvailable == true ? .google : .form
        case .outlook, .other:
            step = .form
        }
        updateGuess()
    }

    /// Ask the core off the main thread whether Google sign-in is configured.
    private func checkGoogleAvailability() {
        let service: MailService = self.service
        availabilityTask = Task { @MainActor [weak self] in
            let available: Bool = (try? await Background.run { service.googleSignInAvailable() }) ?? false
            self?.googleAvailable = available
        }
    }

    /// Back to the welcome screen (not when fixing a password).
    public func back() {
        guard fixingAccountID == nil else {
            return
        }
        cancelGoogleSignIn()
        step = .welcome
        password = ""
        phase = .editing
    }

    /// Change the address; unedited servers follow the guess for its domain.
    ///
    /// - Parameter text: The new address.
    public func setEmail(_ text: String) {
        let line: String = FormText.oneLine(text)
        guard fixingAccountID == nil, line != email else {
            return
        }
        email = line
        if !usernameEdited {
            username = line
        }
        if case .failed = phase {
            phase = .editing
        }
        updateGuess()
    }

    /// Change the user name. A value keeps the user's choice; clearing it
    /// makes the user name follow the address again.
    ///
    /// - Parameter text: The new user name.
    public func setUsername(_ text: String) {
        let line: String = FormText.oneLine(text)
        if line.trimmingCharacters(in: .whitespaces).isEmpty {
            usernameEdited = false
            username = email
        } else {
            usernameEdited = true
            username = line
        }
        if case .failed = phase {
            phase = .editing
        }
    }

    /// The text under the title: what was filled in and the provider's note.
    public var subtitle: String {
        let domain: String = email.split(separator: "@").last.map(String.init) ?? ""
        switch provider {
        case .gmail:
            switch step {
            case .google:
                return fixingAccountID == nil
                    ? "You sign in on Google's page in your browser; Shide never sees your Google password."
                    : "Google needs you to sign in again. You sign in on Google's page in your browser."
            case .welcome, .form:
                return "Sign in with Google is not available in this build. Gmail needs an app password (Google Account › Security › App passwords)."
            }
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
            return step == .google ? "Sign in with Google" : "Gmail account"
        case .outlook:
            return "Outlook account"
        case .other:
            return "Other IMAP account"
        }
    }

    /// Why Connect is not possible yet, if it is not.
    public var connectBlocker: String? {
        if !AddressList.isValid(FormText.used(email)) {
            return "Enter your e-mail address."
        }
        if FormText.used(password).isEmpty {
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
        case .waitingForBrowser, .checking, .adding:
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
        return await finish(secret: secret, auth: .password, servers: servers)
    }

    /// Check the login, store the secret in the Keychain, add the account with
    /// its sign-in method, then hand over to `onAdded`. The secret exists only
    /// in this call; it never reaches an error message.
    ///
    /// - Parameters:
    ///   - secret: The password or refresh token.
    ///   - auth: The sign-in method.
    ///   - servers: The servers.
    /// - Returns: The account id on success.
    func finish(secret rawSecret: String, auth: AuthMethod, servers: ServerInfo) async -> Int64? {
        let address: String = FormText.used(email)
        let displayName: String = FormText.used(name)
        let secret: String = FormText.used(rawSecret)
        // Google always signs in with the address; otherwise the user name, or the address when it is blank.
        let login: String
        switch auth {
        case .google:
            login = address
        case .password:
            login = FormText.used(username).isEmpty ? address : FormText.used(username)
        }
        let service: MailService = self.service
        let secrets: SecretStore = self.secrets
        phase = .checking
        let started: ContinuousClock.Instant = ContinuousClock.now
        do {
            try await Background.run { try service.checkLogin(servers: servers, username: login, secret: secret, auth: auth) }
            checkDuration = ContinuousClock.now - started
        } catch {
            phase = .failed(OnboardingError.classify(error, auth: auth))
            return nil
        }
        phase = .adding
        do {
            // The Keychain key stays the address, so secrets saved before keep working.
            try await Background.run { try secrets.store(secret, for: address) }
        } catch {
            phase = .failed(.keychain(error.localizedDescription))
            return nil
        }
        let accountID: Int64
        do {
            accountID = try await Background.run {
                try service.addAccount(
                    email: address, username: login, displayName: displayName, servers: servers, auth: auth)
            }
        } catch {
            phase = .failed(OnboardingError.classify(error, auth: auth))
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
            imapHost: FormText.used(imapHost),
            imapPort: imap,
            smtpHost: FormText.used(smtpHost),
            smtpPort: smtp
        )
    }

    /// Guess the servers for the address off the main thread, unless the user
    /// edited them. Not on the Google sign-in step: Google accounts always use
    /// Gmail's servers (`googleServers`), whatever their domain.
    private func updateGuess() {
        guard !serversEdited, step != .google else {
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
    /// Google sign-in was cancelled or refused, or Google no longer accepts the sign-in.
    case googleRefused(String)
    /// This build has no Google client configured.
    case googleUnavailable
    /// A server could not be reached.
    case network(String)
    /// The Keychain refused to store the password; the account was not added.
    case keychain(String)
    /// Anything else.
    case other(String)

    /// Group an error from the core.
    ///
    /// - Parameters:
    ///   - error: The error.
    ///   - auth: The sign-in method of the attempt (Google errors read differently).
    /// - Returns: The group.
    static func classify(_ error: Error, auth: AuthMethod = .password) -> OnboardingError {
        guard let shideError = error as? ShideError else {
            // Deliberate fallback: errors that are not the core's own.
            return .other(error.localizedDescription)
        }
        switch (shideError, auth) {
        case (.Login(let message), .password):
            return .login(message)
        case (.Login(let message), .google):
            return .googleRefused(message)
        case (.Invalid, .google):
            return .googleUnavailable
        case (.Network(let message), _):
            return .network(message)
        case (.NotFound(let message), _), (.Invalid(let message), .password), (.Storage(let message), _):
            return .other(message)
        }
    }

    /// The message shown under the form.
    public var text: String {
        switch self {
        case .login:
            return "The server refused the address or password. Check them (Gmail needs an app password)."
        case .googleRefused:
            return "Google sign-in did not complete: it was cancelled, or Google refused it. Try again."
        case .googleUnavailable:
            return "Sign in with Google is not available in this build. Use an app password instead."
        case .network(let detail):
            return "Could not reach the server: \(detail). Check the server names, ports and your connection."
        case .keychain(let detail):
            return "\(detail) The account was not added."
        case .other(let detail):
            return "Could not add the account: \(detail)"
        }
    }
}
