import Foundation
import RimuCore

/// Gmail with an app password: the Gmail layout of the form (a guide in
/// place of the servers), recognising a domain whose mail is Google's in
/// the other forms, and opening Google's pages.
extension OnboardingModel {
    /// What the check of an address found.
    enum Hosting: Sendable {
        /// The account being fixed already uses one of Google's IMAP hosts.
        case gmailAccount
        /// The domain's mail goes through Google; Gmail's servers come along.
        case google(ServerInfo)
        /// The domain's mail goes through Microsoft; Outlook's servers (the
        /// core's guess for an outlook.com address) come along.
        case microsoft(ServerInfo)
        /// Neither Google's nor Microsoft's, or it could not be found out.
        case elsewhere
    }

    /// Whether the form shows the Gmail layout: the app-password guide in
    /// place of the servers, Gmail's servers, the address as the user name.
    public var usesGmailGuide: Bool {
        switch provider {
        case .gmail:
            return step == .form
        case .outlook, .other:
            return false
        }
    }

    /// Whether the form holds Gmail's servers because the address's domain
    /// gets its mail through Google (not when the user's own servers were kept).
    var filledGoogleServers: Bool {
        googleHosted && GmailSetup.isGoogleHost(imapHost)
    }

    /// Whether the notice "Google needs an app password here…" shows: the
    /// domain's mail is Google's, the form is not Gmail's, and it is being
    /// filled in (the checks box takes the place otherwise).
    public var showsGoogleNotice: Bool {
        guard googleHosted, step == .form, !usesGmailGuide else {
            return false
        }
        switch phase {
        case .editing:
            return true
        case .waitingForBrowser, .checking, .adding, .added, .failed:
            return false
        }
    }

    /// The label of the password field.
    public var passwordLabel: String {
        usesGmailGuide || googleHosted ? "App password" : "Password or app password"
    }

    /// "How to get one": switch the form to the Gmail layout, keeping the
    /// name, the address and the typed password.
    public func showGmailGuide() {
        guard !isBusy, step == .form else {
            return
        }
        provider = .gmail
        if case .failed = phase {
            phase = .editing
        }
    }

    /// Open Google's page that creates app passwords in the browser.
    public func openAppPasswords() {
        opener.openUrl(url: GmailSetup.appPasswordsURL)
    }

    /// Open Google's page that turns on 2-Step Verification in the browser.
    public func openTwoStepVerification() {
        opener.openUrl(url: GmailSetup.twoStepVerificationURL)
    }

    /// Find out, off the main thread, whether the address's mail is Google's
    /// (`mailHostedByGoogle`: the domain's MX records), on the Outlook and
    /// other-IMAP forms once the address is valid; when adding an account,
    /// whether it is Microsoft's too (`mailHostedByMicrosoft`, at the same
    /// time). A check for the same domain is not repeated; one for an
    /// earlier domain is cancelled and its answer dropped. When it is
    /// Google's, unedited servers become Gmail's; when it is Microsoft's,
    /// Outlook's (so the Microsoft notice shows). When fixing an account, its
    /// stored IMAP host is looked at first: a Google host switches the form
    /// to the Gmail layout.
    ///
    /// - Parameter delay: How long the address must stay unchanged before
    ///   the lookup starts.
    func updateHosting(after delay: Duration) {
        let address: String = FormText.used(email)
        let checked: Bool
        switch provider {
        case .gmail:
            checked = false
        case .outlook, .other:
            checked = step == .form
        }
        guard checked, AddressList.isValid(address), let domain = address.split(separator: "@").last?.lowercased() else {
            hostingTask?.cancel()
            hostingTask = nil
            hostingDomain = nil
            googleHosted = false
            microsoftHosted = false
            return
        }
        guard domain != hostingDomain else {
            return
        }
        hostingTask?.cancel()
        hostingDomain = domain
        googleHosted = false
        microsoftHosted = false
        let service: MailService = mailService
        let fixing: Int64? = fixingAccountID
        hostingTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else {
                return
            }
            let found: Hosting = await OnboardingModel.hosting(of: address, fixing: fixing, service: service)
            guard !Task.isCancelled, let self, self.hostingDomain == domain else {
                return
            }
            switch found {
            case .gmailAccount:
                self.provider = .gmail
            case .google(let servers):
                self.googleHosted = true
                if !self.serversEdited && !self.hasStoredServers {
                    self.fill(servers)
                }
            case .microsoft(let servers):
                self.microsoftHosted = true
                if !self.serversEdited && !self.hasStoredServers {
                    self.fill(servers)
                }
            case .elsewhere:
                return
            }
        }
    }

    /// Ask the core, off the main thread, who hosts an address's mail (up to
    /// three seconds). Google and, when adding an account, Microsoft are
    /// asked at the same time; their MX records cannot both match, and
    /// Google's answer is taken first.
    ///
    /// - Parameters:
    ///   - address: The address.
    ///   - fixing: The account being fixed, if any.
    ///   - service: The mail core.
    /// - Returns: What was found.
    private nonisolated static func hosting(of address: String, fixing: Int64?, service: MailService) async -> Hosting {
        if let fixing {
            let gmailAccount: Bool = await Background.value {
                (try? service.accountServers(accountId: fixing)).map { GmailSetup.isGoogleHost($0.imapHost) } ?? false
            }
            if gmailAccount {
                return .gmailAccount
            }
        }
        async let google: Bool = Background.value { service.mailHostedByGoogle(email: address) }
        // "Sign in again" keeps the account's own servers: no Microsoft lookup there.
        async let microsoft: Bool = fixing == nil ? Background.value { service.mailHostedByMicrosoft(email: address) } : false
        if await google {
            return .google(await Background.value { service.googleServers() })
        }
        if await microsoft {
            return .microsoft(await Background.value { service.guessServers(email: MicrosoftSetup.sampleAddress) })
        }
        return .elsewhere
    }
}
