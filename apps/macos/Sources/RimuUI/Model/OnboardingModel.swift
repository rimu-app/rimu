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
/// when fixing an account that signs in with Google. "Sign in with Outlook"
/// opens the Microsoft step (address and name, then "Continue with
/// Microsoft" in the browser), which also fixes an account that signs in
/// with Microsoft; the form offers the same sign-in while its IMAP server
/// is Microsoft's (`OnboardingModel+Microsoft.swift`).
/// Every path runs, in order and off the main thread: `checkLogin`, the
/// Keychain write, `addAccount` (with the sign-in method). Only then does the
/// app sync and start live updates (`onAdded`). Browser sign-in comes first
/// on its paths and yields a refresh token, which is treated exactly like a
/// password.
///
/// The password lives in `password` only while the form is being filled in,
/// and a refresh token only in local variables of one attempt; both are
/// cleared as soon as an attempt ends, successful or not, and are never put
/// in an error message, logged or written anywhere but the Keychain.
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
        /// Address and name, then sign in with Microsoft in the browser.
        case microsoft
        /// After the account was added: whether to turn on search by meaning.
        case meaning
    }

    /// The provider chosen on the welcome screen.
    public enum Provider: Equatable, Sendable {
        /// Gmail (app password).
        case gmail
        /// Outlook.com / Microsoft 365 (sign-in with Microsoft in the browser).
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
    /// The user name to sign in with: the address, or the name found with its
    /// servers, until the user edits it.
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
    /// IMAP port (digits only); 993 and 143 choose the security they stand for.
    public var imapPort: String = "993" {
        didSet {
            let cleaned: String = FormText.digits(imapPort)
            if cleaned != imapPort {
                imapPort = cleaned
            } else if imapPort != oldValue {
                serversEdited = true
                imapPortChanged()
            }
        }
    }
    /// How the IMAP connection is encrypted; chosen with `chooseImapSecurity`.
    public internal(set) var imapSecurity: ImapSecurity = .tls {
        didSet {
            if imapSecurity != oldValue { serversEdited = true }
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
    /// What the app calls the account being fixed; empty when adding an account.
    public private(set) var accountName: String = ""
    /// How the account being fixed signs in today; `nil` when adding an account.
    public let fixingAuth: AuthMethod?
    /// Whether the account being fixed was never signed in to on this Mac
    /// (an import added it), so no saved password was refused.
    let isFirstSignIn: Bool
    /// The servers an imported file names for the account, put into the form
    /// for the user to check.
    @ObservationIgnored private let proposed: ServerInfo?
    /// Whether the form is switching an account that signs in with Google to
    /// an app password (`OnboardingModel+Switch.swift`).
    public internal(set) var switchingToAppPassword: Bool = false
    /// Whether the form edits the servers of an account
    /// (`OnboardingModel+EditServers.swift`).
    public let editsServers: Bool
    /// Whether an empty password field keeps the saved password: servers are
    /// being edited and the account has one.
    public internal(set) var keepsSavedPassword: Bool = false
    /// Whether this build can sign in with Google; `nil` until known.
    public private(set) var googleAvailable: Bool?
    /// Whether it asks the network for servers and reads the sign-in clients.
    @ObservationIgnored let looksUp: Bool
    /// Whether this build can sign in with Microsoft; `nil` until known.
    public private(set) var microsoftAvailable: Bool?
    /// Whether the typed address's domain gets its mail through Google (its
    /// MX records or the servers found say so), although the form is not Gmail's.
    public internal(set) var googleHosted: Bool = false
    /// The search for the servers of the typed address, if one was started
    /// (`OnboardingModel+FindServers.swift`).
    var serverSearch: ServerSearch?

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Where the password is stored.
    @ObservationIgnored private let secrets: SecretStore
    /// Awaited before a secret is stored, with the address it is for.
    @ObservationIgnored var willStoreSecret: (@MainActor (String) async -> [String])?
    /// Called once the account is added with the secret stored after
    /// `willStoreSecret`, or could not be and the secret is dealt with, with the address.
    @ObservationIgnored var onSecretSettled: (@MainActor (String) -> Void)?
    /// Called with addresses whose secrets no account uses, since adding one
    /// failed: they are to be deleted (`LeftSecrets.giveBack`).
    @ObservationIgnored var onSecretsLeft: (@MainActor ([String]) async -> Void)?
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
    /// Whether the form was filled with the servers the account has, which
    /// nothing found out about its address replaces.
    @ObservationIgnored private(set) var hasStoredServers: Bool = false
    /// The pending look for a saved password; exposed so tests can await it.
    @ObservationIgnored public internal(set) var savedPasswordTask: Task<Void, Never>?
    /// The pending availability check; exposed so tests can await it.
    @ObservationIgnored public private(set) var availabilityTask: Task<Void, Never>?
    /// The pending search for the address's servers or, when fixing an
    /// account, check of who hosts its mail; exposed so tests can await it.
    @ObservationIgnored public internal(set) var hostingTask: Task<Void, Never>?
    /// How long an address must stay unchanged before its domain is looked
    /// up, so half-typed domains are not; tests set it to zero.
    @ObservationIgnored var hostingDelay: Duration = .milliseconds(400)
    /// Opens the Google and Microsoft sign-in pages and Google's app-password pages in the browser.
    @ObservationIgnored let opener: UrlOpener
    /// Identifies the running browser sign-in (Google or Microsoft); a late result of a cancelled one is ignored.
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
    ///   - suggestedName: What Name starts as (`SuggestedName.forNewAccount`); empty for none.
    ///   - looksUp: Whether it asks the network for servers and reads the
    ///     sign-in clients; not in a snapshot run.
    public init(
        service: MailService, secrets: SecretStore, opener: UrlOpener, suggestedName: String = "", looksUp: Bool = true
    ) {
        self.looksUp = looksUp
        self.name = FormText.oneLine(suggestedName)
        self.service = service
        self.secrets = secrets
        self.opener = opener
        self.fixingAccountID = nil
        self.fixingAuth = nil
        self.isFirstSignIn = false
        self.proposed = nil
        self.editsServers = false
        self.step = .welcome
        checkSignInAvailability()
    }

    /// Start fixing an account's sign-in, with its address fixed: the Google
    /// step for a Google account, the Microsoft step for one that signs in
    /// with Microsoft, the password form otherwise (in the Gmail layout once
    /// the account's IMAP server turns out to be Google's). The form starts
    /// with the servers the account has. Also opens the form to edit those
    /// servers (`OnboardingModel+EditServers.swift`).
    ///
    /// - Parameters:
    ///   - account: The account.
    ///   - editsServers: Whether its servers are being edited rather than its
    ///     sign-in fixed (accounts that sign in with a password only).
    ///   - proposed: The servers an imported file names, for an account that
    ///     has none yet; `nil` to guess them. Gmail's always become its own.
    ///   - service: The mail core.
    ///   - secrets: Where the secret is stored.
    ///   - opener: Opens the Google sign-in page in the browser.
    ///   - looksUp: As for a new account.
    public init(
        fixing account: AccountInfo, editsServers: Bool = false, proposed: ServerInfo? = nil, service: MailService,
        secrets: SecretStore, opener: UrlOpener, looksUp: Bool = true
    ) {
        self.looksUp = looksUp
        self.service = service
        self.secrets = secrets
        self.opener = opener
        self.fixingAccountID = account.id
        self.fixingAuth = account.auth
        self.isFirstSignIn = !account.canSync
        self.proposed = proposed
        self.editsServers = editsServers
        self.accountName = AccountText.name(of: account)
        self.name = account.displayName
        self.email = account.email
        let login: String = account.username.isEmpty ? account.email : account.username
        self.username = login
        self.usernameEdited = login != account.email
        switch account.auth {
        case .google:
            self.step = .google
            self.provider = .gmail
        case .microsoft:
            self.step = .microsoft
            self.provider = .outlook
        case .password:
            self.step = .form
            if let proposed, GmailSetup.isGoogleHost(proposed.imapHost) {
                self.provider = .gmail
            }
        }
        if editsServers {
            checkSavedPassword()
        } else {
            checkFixedHosting()
        }
        updateGuess()
        checkSignInAvailability()
    }

    // MARK: Steps

    /// Choose a provider and show its screen: the form (servers guessed from
    /// the address) for Gmail and other IMAP accounts, the Microsoft step for
    /// Outlook. Gmail gets the app-password form too, whether or not this
    /// build can sign in with Google.
    ///
    /// - Parameter provider: The provider.
    public func choose(_ provider: Provider) {
        self.provider = provider
        switch provider {
        case .gmail, .other:
            step = .form
        case .outlook:
            step = .microsoft
        }
        updateServerSearch(after: .zero)
        updateGuess()
    }

    /// Ask the core off the main thread whether Google and Microsoft sign-in
    /// are configured, so the welcome screen knows before anything is typed.
    private func checkSignInAvailability() {
        guard looksUp else {
            return
        }
        let service: MailService = self.service
        availabilityTask = Task { @MainActor [weak self] in
            let available: (google: Bool, microsoft: Bool) = await Background.value {
                (service.googleSignInAvailable(), service.microsoftSignInAvailable())
            }
            self?.googleAvailable = available.google
            self?.microsoftAvailable = available.microsoft
        }
    }

    /// Back to the welcome screen (not when fixing a password).
    public func back() {
        guard fixingAccountID == nil else {
            return
        }
        cancelBrowserSignIn()
        step = .welcome
        password = ""
        phase = .editing
    }

    /// Change the address; unedited servers follow the guess for its domain,
    /// then what is found for it (`updateServerSearch`).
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
        updateServerSearch(after: hostingDelay)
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

    /// Fill in the user name found with the servers, unless the user typed one.
    ///
    /// - Parameter found: The user name; empty for the address.
    func fillUsername(_ found: String) {
        if !usernameEdited {
            username = found.isEmpty ? email : found
        }
    }

    /// The text under the title: what was filled in and the provider's note.
    public var subtitle: String {
        if switchingToAppPassword {
            return Self.switchSubtitle
        }
        if editsServers {
            return accountLine
        }
        let domain: String = email.split(separator: "@").last.map(String.init) ?? ""
        switch provider {
        case .gmail:
            switch step {
            case .google:
                return fixingAccountID == nil
                    ? "You sign in on Google's page in your browser; Rimu never sees your Google password."
                    : "Google needs you to sign in again. You sign in on Google's page in your browser."
            case .welcome, .form, .microsoft, .meaning:
                return GmailSetup.subtitle
            }
        case .outlook:
            return MicrosoftSetup.subtitle
        case .other:
            if filledGoogleServers {
                return "\(domain) gets its mail through Google, so we filled in Gmail’s servers. Check the rest."
            }
            if isFirstSignIn {
                return accountLine
            }
            if fixingAccountID != nil {
                return "The server refused the saved password. Enter it again."
            }
            return domain.isEmpty
                ? "Enter your address and we fill in what we can find. Check the rest."
                : "We filled in what we could find for \(domain). Check the rest."
        }
    }

    /// The account being fixed: "Personal · me@example.org", or its address alone.
    private var accountLine: String {
        accountName == email ? email : "\(accountName) · \(email)"
    }

    /// The title of the form.
    public var title: String {
        if switchingToAppPassword {
            return Self.switchTitle
        }
        if editsServers {
            return Self.editServersTitle
        }
        if fixingAccountID != nil {
            return "Sign in again"
        }
        switch provider {
        case .gmail:
            return step == .google ? "Sign in with Google" : "Gmail account"
        case .outlook:
            return MicrosoftSetup.title
        case .other:
            return "Other IMAP account"
        }
    }

    /// Why Connect is not possible yet, if it is not.
    public var connectBlocker: String? {
        if !AddressList.isValid(FormText.used(email)) {
            return "Enter your e-mail address."
        }
        if FormText.used(password).isEmpty && !keepsSavedPassword {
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
    /// is disabled (`canConnect`: something is missing, an attempt runs, the
    /// servers are still being looked up, or
    /// the IMAP host is Microsoft's, where "Continue with Microsoft" takes
    /// Connect's place).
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
            let typedPassword: String = password
            password = ""
            guard editsServers else {
                return await finish(secret: typedPassword, auth: .password, servers: typed)
            }
            // Busy from here on, so a second Save cannot start while the Keychain is read.
            phase = .checking
            guard let secret = await passwordForServers(typed: typedPassword) else {
                keepsSavedPassword = false
                phase = .editing
                return nil
            }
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
        let typedLogin: String = FormText.used(username).isEmpty ? address : FormText.used(username)
        let login: String
        let secret: String
        // For a password sent to a Google host: whether it had an app password's shape. Never the secret itself.
        let appPasswordShape: Bool?
        switch auth {
        case .google:
            login = address
            secret = FormText.used(rawSecret)
            appPasswordShape = nil
        case .microsoft:
            login = typedLogin
            secret = FormText.used(rawSecret)
            appPasswordShape = nil
        case .password:
            login = usesGmailGuide ? address : typedLogin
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
        guard !isFinished else {
            // Cancelled meanwhile (`cancelEditingServers`).
            return nil
        }
        phase = .adding
        let left: [String] = await willStoreSecret?(address) ?? []
        // What is there now: put back if the account cannot be added, switched or edited.
        let replaced: String?
        do {
            // The Keychain key stays the address, so secrets saved before keep working.
            replaced = try await Background.run {
                let previous: String? = secrets.currentSecret(for: address)
                // The check may already have traded a refresh token for a newer one: keep that one.
                try secrets.store(SecretRotation.newest(of: secret, auth: auth, service: service), for: address)
                return previous
            }
        } catch {
            onSecretSettled?(address)
            if !left.isEmpty {
                await onSecretsLeft?(left)
            }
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
            if fixingAccountID != nil, !switchingToAppPassword, !editsServers {
                // The account's old password was refused and this one works: it
                // stays, unless the account is gone by now.
                onSecretSettled?(address)
                await onSecretsLeft?([address])
            } else {
                await restoreSecret(replaced, for: address, left: left)
            }
            phase = .failed(OnboardingError.classify(error, auth: auth, appPasswordShape: appPasswordShape))
            return nil
        }
        onSecretSettled?(address)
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
            smtpPort: smtp,
            imapSecurity: imapSecurity
        )
    }

    /// Fill in the servers off the main thread, unless the user edited them:
    /// the ones the account being fixed has, else a guess for the address
    /// (no lookup), which shows until its servers are found and does not
    /// replace found ones. Not on the Google sign-in step: Google accounts
    /// always use Gmail's servers (`googleServers`), whatever their domain;
    /// nor on the Microsoft step, which uses Outlook's (`microsoftServers`).
    private func updateGuess() {
        switch step {
        case .google, .microsoft:
            return
        case .welcome, .form, .meaning:
            break
        }
        guard !serversEdited, serverSearch?.hasFilledServers != true else {
            return
        }
        guessTask?.cancel()
        let address: String = providerAddress
        guard address.contains("@") else {
            return
        }
        if let proposed {
            hasStoredServers = true
            fill(proposed)
            return
        }
        let service: MailService = self.service
        let fixing: Int64? = fixingAccountID
        guessTask = Task { @MainActor [weak self] in
            let stored: ServerInfo? = await Background.value {
                fixing.flatMap { try? service.accountServers(accountId: $0) }.flatMap { $0.imapHost.isEmpty ? nil : $0 }
            }
            if let stored {
                guard let self, !self.serversEdited else {
                    return
                }
                self.hasStoredServers = true
                self.fill(stored)
                return
            }
            guard let guess = try? await Background.run({ service.guessServers(email: address) }),
                !Task.isCancelled, let self, !self.serversEdited, !self.googleHosted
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
        // After the port, which may choose a security of its own.
        imapSecurity = found.imapSecurity ?? Self.impliedImapSecurity(port: found.imapPort)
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
    /// Microsoft sign-in was cancelled or refused, or Microsoft no longer accepts the sign-in.
    case microsoftRefused(String)
    /// This build has no Microsoft client id configured.
    case microsoftUnavailable
    /// A server could not be reached: the core's sentences on what went wrong and what to check.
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
        case (.Login(let message), .microsoft):
            return .microsoftRefused(message)
        case (.Invalid, .microsoft):
            return .microsoftUnavailable
        case (.Network(let message), _):
            return .network(message)
        case (.NotFound(let message), _), (.Invalid(let message), .password), (.Storage(let message), _),
            (.SenderChanged(let message), _), (.MailboxProtected(let message), _), (.MailboxBusy(let message), _),
            (.MailboxNameInvalid(_, let message), _), (.MailboxExists(let message), _):
            return .other(message)
        }
    }

    /// The message shown under the form.
    public var text: String {
        switch self {
        case .login:
            return "The server refused the address or password. Check them."
        case .googlePassword(looksLikeAppPassword: false):
            return "Google refused this password. It is not an app password."
        case .googlePassword(looksLikeAppPassword: true):
            return "Google refused this app password. Check the address; "
                + "app passwords stop working when the Google password changes."
        case .googleRefused:
            return "Google sign-in did not complete: it was cancelled, or Google refused it. Try again."
        case .googleUnavailable:
            return "Sign in with Google isn't available. Use an app password instead."
        case .microsoftRefused:
            return "Microsoft sign-in did not complete: it was cancelled, or Microsoft refused it. Try again."
        case .microsoftUnavailable:
            return "Sign in with Microsoft isn’t available in this build of Rimu."
        case .network(let detail):
            return detail
        case .keychain(let detail):
            return "\(detail) The account was not added."
        case .other(let detail):
            return "Could not add the account: \(detail)"
        }
    }
}
