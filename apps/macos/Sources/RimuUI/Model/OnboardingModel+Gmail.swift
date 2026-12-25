import Foundation
import RimuCore

/// Gmail with an app password: the Gmail layout of the form (a guide in
/// place of the servers), recognising a domain whose mail is Google's in
/// the other forms, and opening Google's pages.
extension OnboardingModel {
    /// What the check of an account being fixed found.
    enum Hosting: Sendable {
        /// The account already uses one of Google's IMAP hosts.
        case gmailAccount
        /// The domain's mail goes through Google; Gmail's servers come along.
        case google(ServerInfo)
        /// Not Google's, or it could not be found out.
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

    /// Find out, off the main thread, whether the mail of the account being
    /// fixed is Google's, on the password form. Its stored IMAP host is
    /// looked at first: a Google host switches the form to the Gmail layout.
    /// Else its domain is asked (`mailHostedByGoogle`: the MX records); the
    /// account keeps the servers it has. (An address being added is looked
    /// up by `updateServerSearch`.)
    func checkFixedHosting() {
        let address: String = FormText.used(email)
        guard step == .form, let fixing = fixingAccountID, AddressList.isValid(address) else {
            return
        }
        let service: MailService = mailService
        hostingTask = Task { @MainActor [weak self] in
            let found: Hosting = await OnboardingModel.hosting(of: address, fixing: fixing, service: service)
            guard !Task.isCancelled, let self else {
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
            case .elsewhere:
                return
            }
        }
    }

    /// Ask the core, off the main thread, who hosts an account's mail (up to
    /// three seconds).
    ///
    /// - Parameters:
    ///   - address: The account's address.
    ///   - fixing: The account.
    ///   - service: The mail core.
    /// - Returns: What was found.
    private nonisolated static func hosting(of address: String, fixing: Int64, service: MailService) async -> Hosting {
        await Background.value {
            if let stored = try? service.accountServers(accountId: fixing), GmailSetup.isGoogleHost(stored.imapHost) {
                return .gmailAccount
            }
            return service.mailHostedByGoogle(email: address) ? .google(service.googleServers()) : .elsewhere
        }
    }
}
