import Foundation
import RimuCore

/// What the onboarding knows about Microsoft (Figma "27 · Sign in with
/// Microsoft"): Outlook.com and Microsoft 365 take no password over IMAP;
/// the user signs in on Microsoft's page in the browser.
public enum MicrosoftSetup {
    /// Microsoft's own IMAP hosts, lower case.
    static let imapHosts: Set<String> = ["outlook.office365.com", "outlook.office.com", "imap-mail.outlook.com"]

    /// Host suffixes (with the leading dot) under which every host is Microsoft's.
    static let hostSuffixes: [String] = [".office365.com", ".outlook.com"]

    /// The title of the Microsoft step when adding an account.
    public static let title: String = "Sign in with Outlook"

    /// The welcome screen's Outlook button in a build that has no Microsoft client.
    static let unavailableTitle: String = "Outlook, not in this build"

    /// The line under the Microsoft step's title.
    public static let subtitle: String = "You sign in on Microsoft’s page in your browser. Rimu never sees your password."

    /// The button that opens Microsoft's page.
    public static let continueTitle: String = "Continue with Microsoft"

    /// The notice shown in the checks box's place while the IMAP host is Microsoft's.
    public static let notice: String = "Outlook and Microsoft 365 sign in on Microsoft’s page, not with a password here."

    /// Whether an IMAP host is Microsoft's: outlook.office365.com,
    /// outlook.office.com, imap-mail.outlook.com, or any host under
    /// office365.com or outlook.com.
    ///
    /// - Parameter host: The host as typed or stored (any case, spaces around it ignored).
    /// - Returns: `true` for a Microsoft host.
    public static func isMicrosoftHost(_ host: String) -> Bool {
        let used: String = FormText.used(host).lowercased()
        return imapHosts.contains(used) || hostSuffixes.contains { used.hasSuffix($0) }
    }
}

/// Signing in with Microsoft: on the Microsoft step ("Sign in with Outlook",
/// and "Sign in again" for an account that signs in with Microsoft) and in
/// the "Other IMAP account" form while its IMAP host is Microsoft's, where
/// the password field is dimmed, the notice shows and "Continue with
/// Microsoft" takes Connect's place. The browser step, cancelling and
/// handing the refresh token to the shared check → Keychain → add sequence
/// work as for Google.
extension OnboardingModel {
    /// Whether the welcome screen's Outlook button can be pressed: not in a
    /// build known to have no Microsoft client.
    var offersOutlook: Bool {
        microsoftAvailable != false
    }

    /// The title of the welcome screen's Outlook button.
    var outlookButtonTitle: String {
        offersOutlook ? MicrosoftSetup.title : MicrosoftSetup.unavailableTitle
    }

    /// Whether the form signs in with Microsoft instead of a password: its
    /// IMAP host field holds a Microsoft host, on a form that is not Gmail's,
    /// while adding an account ("Sign in again" for a password account keeps
    /// the password form).
    public var usesMicrosoftSignIn: Bool {
        step == .form && fixingAccountID == nil && !usesGmailGuide && MicrosoftSetup.isMicrosoftHost(imapHost)
    }

    /// Whether the notice "Outlook and Microsoft 365 sign in on Microsoft’s
    /// page…" shows in the checks box's place: the form signs in with
    /// Microsoft and is being filled in (the checks box takes the place
    /// while an attempt runs and after it failed).
    public var showsMicrosoftNotice: Bool {
        guard usesMicrosoftSignIn else {
            return false
        }
        switch phase {
        case .editing:
            return true
        case .waitingForBrowser, .checking, .adding, .added, .failed:
            return false
        }
    }

    /// Whether Connect can be pressed: nothing is missing, no attempt runs,
    /// the servers shown are final (`isWaitingForServers`) and the form does
    /// not sign in with Microsoft.
    public var canConnect: Bool {
        connectBlocker == nil && !isBusy && !usesMicrosoftSignIn && !isWaitingForServers
    }

    /// The notice's text: where a Microsoft account signs in, or that this
    /// build cannot sign in there.
    var microsoftNotice: String {
        offersOutlook ? MicrosoftSetup.notice : OnboardingError.microsoftUnavailable.text
    }

    /// Why "Continue with Microsoft" is not possible yet, if it is not: in
    /// the form, the build has no Microsoft client or a server is missing;
    /// or the address is missing or malformed. A password is not asked for.
    public var microsoftBlocker: String? {
        if usesMicrosoftSignIn && !offersOutlook {
            return microsoftNotice
        }
        if !AddressList.isValid(FormText.used(email)) {
            return "Enter your e-mail address."
        }
        switch step {
        case .form:
            if FormText.used(imapHost).isEmpty || FormText.used(smtpHost).isEmpty {
                return "Enter the IMAP and SMTP servers."
            }
            if servers == nil {
                return "Ports are numbers, such as 993 and 587."
            }
            return nil
        case .welcome, .google, .microsoft, .meaning:
            return nil
        }
    }

    /// Whether "Continue with Microsoft" can be pressed: nothing is missing,
    /// no attempt runs and the servers shown are final.
    public var canContinueWithMicrosoft: Bool {
        microsoftBlocker == nil && !isBusy && !isWaitingForServers
    }

    /// Sign in with Microsoft in the browser (off the main thread), then
    /// check, store and add the account like the password path, with the
    /// refresh token as the secret. The form's servers and user name are
    /// used as typed; the Microsoft step uses the servers of the account
    /// being fixed, else Outlook's (`microsoftServers`). A typed password is
    /// dropped unused. A cancelled attempt's late result is ignored.
    ///
    /// - Returns: The account id on success.
    @discardableResult
    public func continueWithMicrosoft() async -> Int64? {
        guard canContinueWithMicrosoft else {
            return nil
        }
        let typed: ServerInfo?
        switch step {
        case .form:
            guard usesMicrosoftSignIn, let servers else {
                return nil
            }
            typed = servers
        case .microsoft:
            typed = nil
        case .welcome, .google, .meaning:
            return nil
        }
        password = ""
        let service: MailService = mailService
        let opener: UrlOpener = self.opener
        let address: String = FormText.used(email)
        let hint: String = FormText.used(username).isEmpty ? address : FormText.used(username)
        guard let token = await browserSignIn(auth: .microsoft, { try service.signInWithMicrosoft(loginHint: hint, opener: opener) })
        else {
            return nil
        }
        let servers: ServerInfo
        if let typed {
            servers = typed
        } else {
            let fixing: Int64? = fixingAccountID
            servers = await Background.value {
                if let fixing, let kept = try? service.accountServers(accountId: fixing), !kept.imapHost.isEmpty {
                    return kept
                }
                return service.microsoftServers()
            }
        }
        return await finish(secret: token, auth: .microsoft, servers: servers)
    }

    /// Abandon the browser step: the UI returns to editing at once; the
    /// blocked bridge call times out in the background and its result is ignored.
    public func cancelMicrosoftSignIn() {
        cancelBrowserSignIn()
    }
}
