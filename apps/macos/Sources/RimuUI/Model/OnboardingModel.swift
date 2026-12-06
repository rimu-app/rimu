import Foundation
import Observation
import RimuCore

/// Adding an account (or fixing its sign-in), after the Figma "Onboarding" frames.
///
/// Steps: the welcome screen (Gmail, Outlook, other IMAP), then the form
/// with the account (name, address, password) beside the servers (guessed
/// from the address until the user edits them). Gmail's form shows a guide
/// to getting an app password in place of the servers, which are always
/// Gmail's there (`OnboardingModel+Gmail.swift`). The Google step (address
/// and name, then "Continue with Google" in the browser) is reached only
/// when fixing an account that signs in with Google.
/// Both paths run, in order and off the main thread: `checkLogin`, the
/// Keychain write, `addAccount` (with the sign-in method). Only then does the
/// app sync and start live updates (`onAdded`). Google sign-in comes first
/// on its path and yields a refresh token, which is treated exactly like a
/// password.
///
/// The password lives in `password` only while the form is being filled in,
/// and a refresh token only in local variables of one attempt; both are
/// cleared as soon as an attempt ends, successful or not, and are never put
/// in an error message, logged or written anywhere but the Keychain.
/// Microsoft sign-in is not built: Outlook uses an app password.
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
        /// After the account was added: whether to turn on search by meaning.
        case meaning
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
    public internal(set) var step: Step
    /// Whether the window should close: the account was added and, where
    /// the "Search by meaning" step showed, the user answered it.
    public internal(set) var isFinished: Bool = false
    /// The chosen provider. `.gmail` on the form means the Gmail layout (the app-password guide).
    public internal(set) var provider: Provider = .other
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
    /// How the account being fixed signs in today; `nil` when adding an account.
    public let fixingAuth: AuthMethod?
    /// Whether the form is switching an account that signs in with Google to
    /// an app password (`OnboardingModel+Switch.swift`).
    public internal(set) var switchingToAppPassword: Bool = false
    /// Whether this build can sign in with Google; `nil` until known.
    public private(set) var googleAvailable: Bool?
    /// Whether the typed address's domain gets its mail through Google (its
    /// MX records say so), although the form is not Gmail's.
    public internal(set) var googleHosted: Bool = false
    /// Whether the typed address's domain gets its mail through Microsoft
    /// (its MX records say so); its servers were then filled in as Outlook's.
    public internal(set) var microsoftHosted: Bool = false

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Where the password is stored.
    @ObservationIgnored private let secrets: SecretStore
    /// Called after the account was added (or its password fixed), with its id.
    @ObservationIgnored var onAdded: (@MainActor (Int64) async -> Void)?
    /// Asked once the account was added: whether to show the "Search by
    /// meaning" step before the window closes. Not set when fixing a sign-in.
    @ObservationIgnored var offersSearchByMeaning: (@MainActor () async -> Bool)?
    /// Told the answer given on the "Search by meaning" step.
    @ObservationIgnored var onSearchByMeaningChoice: (@MainActor (Bool) -> Void)?
    /// How long the last successful sign-in check took (the Activity log's "Signed in").
    @ObservationIgnored public private(set) var checkDuration: Duration?
    /// The pending server guess; exposed so tests can await it.
    @ObservationIgnored public private(set) var guessTask: Task<Void, Never>?
    /// The pending availability check; exposed so tests can await it.
    @ObservationIgnored public private(set) var availabilityTask: Task<Void, Never>?
    /// The pending check of who hosts the address's mail; exposed so tests can await it.
    @ObservationIgnored public internal(set) var hostingTask: Task<Void, Never>?
    /// The domain `googleHosted` and `microsoftHosted` (or the pending check) are about.
    @ObservationIgnored var hostingDomain: String?
    /// How long an address must stay unchanged before its domain is looked
    /// up, so half-typed domains are not; tests set it to zero.
    @ObservationIgnored var hostingDelay: Duration = .milliseconds(400)
    /// Opens the Google sign-in page and Google's app-password pages in the browser.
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
        self.fixingAuth = nil
        self.step = .welcome
        checkGoogleAvailability()
    }

    /// Start fixing an account's sign-in, with its address fixed: the Google
    /// step for a Google account, the password form otherwise (in the Gmail
    /// layout once the account's IMAP server turns out to be Google's).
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
        self.fixingAuth = account.auth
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
        updateHosting(after: .zero)
        updateGuess()
        checkGoogleAvailability()
    }

    // MARK: Steps

    /// Choose a provider and show its form (servers guessed from the
    /// address). Gmail gets the app-password form too, whether or not this
    /// build can sign in with Google.
    ///
    /// - Parameter provider: The provider.
    public func choose(_ provider: Provider) {
        self.provider = provider
        step = .form
        updateHosting(after: .zero)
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
        updateHosting(after: hostingDelay)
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
        if switchingToAppPassword {
            return Self.switchSubtitle
        }
        let domain: String = email.split(separator: "@").last.map(String.init) ?? ""
        switch provider {
        case .gmail:
            switch step {
            case .google:
                return fixingAccountID == nil
                    ? "You sign in on Google's page in your browser; Rimu never sees your Google password."
                    : "Google needs you to sign in again. You sign in on Google's page in your browser."
            case .welcome, .form, .meaning:
                return GmailSetup.subtitle
            }
        case .outlook:
            if filledGoogleServers {
                return "\(domain) gets its mail through Google, so we filled in Gmail’s servers. Check the rest."
            }
            return "Use an app password if your account allows it. Sign-in with Microsoft is not built yet."
        case .other:
            if filledGoogleServers {
                return "\(domain) gets its mail through Google, so we filled in Gmail’s servers. Check the rest."
            }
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
        if switchingToAppPassword {
            return Self.switchTitle
        }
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
            return usesGmailGuide ? "Enter the app password." : "Enter the password."
        }
        if usesGmailGuide {
            // The Gmail layout has no server fields: it always uses Gmail's servers.
            return nil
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
    /// first failure; the password is cleared either way. The Gmail layout
    /// connects to Gmail's servers (`googleServers`), whatever the form's
    /// hidden server fields hold. Refused, changing nothing, while Connect
    /// is disabled (`canConnect`: something is missing, an attempt runs, or
    /// the IMAP host is Microsoft's).
    ///
    /// - Returns: The account id on success, `nil` when refused or failed.
    @discardableResult
    public func connect() async -> Int64? {
        guard canConnect else {
            return nil
        }
        guard usesGmailGuide else {
            guard let typed = servers else {
                return nil
            }
            let secret: String = password
            password = ""
            return await finish(secret: secret, auth: .password, servers: typed)
        }
        let secret: String = password
        password = ""
        let service: MailService = self.service
        // Busy from here on, so a second Connect cannot start during the hop.
        phase = .checking
        let gmail: ServerInfo = await Background.value { service.googleServers() }
        return await finish(secret: secret, auth: .password, servers: gmail)
    }

    /// Check the login, store the secret in the Keychain, add the account with
    /// its sign-in method, then hand over to `onAdded`. The secret exists only
    /// in this call; it never reaches an error message. A password for one
    /// of Google's IMAP hosts is sent as an app password: without its spaces
    /// when it has that shape (`FormText.appPassword`).
    ///
    /// - Parameters:
    ///   - secret: The password or refresh token.
    ///   - auth: The sign-in method.
    ///   - servers: The servers.
    /// - Returns: The account id on success.
    func finish(secret rawSecret: String, auth: AuthMethod, servers: ServerInfo) async -> Int64? {
        let address: String = FormText.used(email)
        let displayName: String = FormText.used(name)
        // Google (sign-in or the Gmail layout) always signs in with the address;
        // otherwise the user name, or the address when it is blank.
        let login: String
        let secret: String
        // For a password sent to a Google host: whether it had an app password's shape. Never the secret itself.
        let appPasswordShape: Bool?
        switch auth {
        case .google:
            login = address
            secret = FormText.used(rawSecret)
            appPasswordShape = nil
        case .password:
            login = usesGmailGuide || FormText.used(username).isEmpty ? address : FormText.used(username)
            if GmailSetup.isGoogleHost(servers.imapHost) {
                secret = FormText.appPassword(rawSecret)
                appPasswordShape = FormText.looksLikeAppPassword(rawSecret)
            } else {
                secret = FormText.used(rawSecret)
                appPasswordShape = nil
            }
        }
        let service: MailService = self.service
        let secrets: SecretStore = self.secrets
        phase = .checking
        let started: ContinuousClock.Instant = ContinuousClock.now
        do {
            try await Background.run { try service.checkLogin(servers: servers, username: login, secret: secret, auth: auth) }
            checkDuration = ContinuousClock.now - started
        } catch {
            phase = .failed(OnboardingError.classify(error, auth: auth, appPasswordShape: appPasswordShape))
            return nil
        }
        phase = .adding
        // A switch replaces a working secret: remember it, to put it back if the account cannot be updated.
        let switching: Bool = switchingToAppPassword
        let replaced: String?
        do {
            // The Keychain key stays the address, so secrets saved before keep working.
            replaced = try await Background.run {
                let previous: String? = switching ? secrets.secret(for: address) : nil
                try secrets.store(secret, for: address)
                return previous
            }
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
            if switching {
                await restoreSecret(replaced, for: address)
            }
            phase = .failed(OnboardingError.classify(error, auth: auth, appPasswordShape: appPasswordShape))
            return nil
        }
        phase = .added(accountID: accountID)
        if await offersSearchByMeaning?() == true {
            step = .meaning
        } else {
            isFinished = true
        }
        await onAdded?(accountID)
        return accountID
    }

    /// The answer on the "Search by meaning" step: hand it over and let the
    /// window close.
    ///
    /// - Parameter enabled: `true` for "Turn on", `false` for "Not now".
    public func chooseSearchByMeaning(_ enabled: Bool) {
        guard step == .meaning, !isFinished else {
            return
        }
        onSearchByMeaningChoice?(enabled)
        isFinished = true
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
    /// Gmail's servers (`googleServers`), whatever their domain. A guess is
    /// dropped when the domain's mail turned out to be Google's or
    /// Microsoft's meanwhile (`googleHosted`, `microsoftHosted`): their
    /// servers are filled in then.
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
                !Task.isCancelled, let self, !self.serversEdited, !self.googleHosted, !self.microsoftHosted
            else {
                return
            }
            self.fill(guess)
        }
    }

    /// Put servers the app found into the form; they stay "not edited", so
    /// a later guess may replace them.
    ///
    /// - Parameter found: The servers.
    func fill(_ found: ServerInfo) {
        imapHost = found.imapHost
        imapPort = String(found.imapPort)
        smtpHost = found.smtpHost
        smtpPort = String(found.smtpPort)
        serversEdited = false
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
    /// One of Google's hosts refused a password. The flag says whether what
    /// was sent had an app password's shape (16 letters); the secret itself
    /// is never kept.
    case googlePassword(looksLikeAppPassword: Bool)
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
    ///   - appPasswordShape: For a password sent to one of Google's hosts,
    ///     whether it had an app password's shape; `nil` for any other host.
    /// - Returns: The group.
    static func classify(_ error: Error, auth: AuthMethod = .password, appPasswordShape: Bool? = nil) -> OnboardingError {
        guard let rimuError = error as? RimuError else {
            // Deliberate fallback: errors that are not the core's own.
            return .other(error.localizedDescription)
        }
        switch (rimuError, auth) {
        case (.Login(let message), .password):
            if let appPasswordShape {
                return .googlePassword(looksLikeAppPassword: appPasswordShape)
            }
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
            return "The server refused the address or password. Check them."
        case .googlePassword(looksLikeAppPassword: false):
            return "Google refused this password. Gmail accepts only an app password here, not your normal Google password. "
                + "Create one with Open App passwords and paste it."
        case .googlePassword(looksLikeAppPassword: true):
            return "Google refused this app password. Check the address and that all 16 letters were copied, "
                + "or create a new one: app passwords stop working when the Google password changes."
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
