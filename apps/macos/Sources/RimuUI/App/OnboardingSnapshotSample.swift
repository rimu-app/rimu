import AppKit
import Foundation
import RimuCore

/// Development snapshots only: `RIMU_SNAPSHOT_ONBOARDING=<state>` opens Add
/// Account in a state of the Figma "Onboarding" frames, with sample values
/// held in memory. Nothing is connected, stored or added.
@MainActor
enum OnboardingSnapshotSample {
    /// The states that can be shown.
    enum State: String, CaseIterable {
        /// The "Other IMAP account" form with a sample address and name.
        case other
        /// The same form with servers found for the address, IMAP with
        /// STARTTLS, and a typed password (Figma 662:97029).
        case startTls = "starttls"
        /// That form with the menu of the IMAP security open.
        case startTlsMenu = "starttls-menu"
        /// The Gmail form: the account beside the app-password guide.
        case gmail
        /// The Gmail form after Google refused a normal password.
        case gmailRefused = "gmail-refused"
        /// The Gmail form after Google refused something shaped like an app password.
        case gmailRefusedAppPassword = "gmail-refused-app-password"
        /// The "Other IMAP account" form for a domain whose mail is Google's:
        /// Gmail's servers and the "How to get one" notice.
        case googleHosted = "google-hosted"
        /// The "Other IMAP account" form for an outlook.com address: the
        /// core's Outlook servers, the dimmed password field, the Microsoft
        /// notice and "Continue with Microsoft".
        case microsoft
        /// The Microsoft step opened by "Sign in with Outlook", with the
        /// sample name and address.
        case microsoftSignIn = "microsoft-sign-in"
        /// The Microsoft step while the browser sign-in runs: the checks
        /// line and Cancel.
        case microsoftWaiting = "microsoft-waiting"
        /// The Microsoft step after a sign-in that did not complete.
        case microsoftRefused = "microsoft-refused"
        /// "Sign in again" for an account that signs in with Microsoft.
        case microsoftFix = "microsoft-fix"
        /// The welcome screen with its three provider buttons.
        case welcome
        /// "Sign in again" for an account that signs in with Google, with
        /// "Use an app password instead" at the bottom left.
        case googleFix = "google-fix"
        /// The form that switches that account to an app password.
        case switchAppPassword = "switch-app-password"
        /// "Edit servers…" of a password account, with the frame's values.
        case editServers = "edit-servers"
        /// The "Search by meaning" step shown after an account was added.
        case searchByMeaning = "search-by-meaning"
    }

    /// A sample account that signs in with Google; it exists in memory only.
    private static let googleAccount: AccountInfo = AccountInfo(
        id: -1, email: gmailAddress, username: gmailAddress, displayName: name, signature: "", canSync: true,
        auth: .google, usesLabels: true, addresses: [])

    /// A sample account that signs in with Microsoft; it exists in memory only.
    private static let microsoftAccount: AccountInfo = AccountInfo(
        id: -2, email: outlookAddress, username: outlookAddress, displayName: name, signature: "", canSync: true,
        auth: .microsoft, usesLabels: false, addresses: [])

    /// A sample account that signs in with a password; it exists in memory only.
    private static let passwordAccount: AccountInfo = AccountInfo(
        id: -3, email: "robin@fastmail.example", username: "robin@fastmail.example", displayName: name, label: "Personal",
        signature: "", canSync: true, auth: .password, usesLabels: false, addresses: [])

    /// The sample name: nobody's.
    private static let name: String = "Robin Vale"

    /// The sample Gmail address. The domain has to be Google's, so the name
    /// before it is one Gmail does not give out (it asks for 6 characters).
    private static let gmailAddress: String = "robin@gmail.com"

    /// The sample Outlook address. The domain has to be Microsoft's, so the
    /// name before it is the one the forms use for "your address".
    private static let outlookAddress: String = "you@outlook.com"

    /// Open Add Account in a state.
    ///
    /// - Parameters:
    ///   - state: The state.
    ///   - model: The window model.
    static func show(_ state: State, in model: AppModel) {
        switch state {
        case .other, .startTls, .startTlsMenu, .gmail, .gmailRefused, .gmailRefusedAppPassword, .googleHosted, .microsoft, .searchByMeaning,
            .microsoftSignIn, .microsoftWaiting, .microsoftRefused, .welcome:
            model.beginOnboarding()
        case .googleFix, .switchAppPassword:
            model.beginSignInFix(account: googleAccount)
        case .microsoftFix:
            model.beginSignInFix(account: microsoftAccount)
        case .editServers:
            model.beginSignInFix(account: passwordAccount, editsServers: true)
        }
        guard let onboarding: OnboardingModel = model.onboarding else {
            return
        }
        switch state {
        case .other:
            onboarding.choose(.other)
            onboarding.name = name
            onboarding.setEmail("robin@example.org")
            // The guess alone: a snapshot looks nothing up.
            onboarding.cancelServerSearch()
        case .startTls, .startTlsMenu:
            onboarding.choose(.other)
            onboarding.name = name
            onboarding.setEmail("robin@example.org")
            onboarding.cancelServerSearch()
            onboarding.show(
                FoundServers(
                    servers: ServerInfo(
                        imapHost: "mail.example.org", imapPort: 143, smtpHost: "mail.example.org", smtpPort: 587,
                        imapSecurity: .startTls),
                    username: "", source: .mailDomain, outsideDomain: false))
            onboarding.password = OnboardingModel.savedPasswordDots
            if state == .startTlsMenu {
                openSecurityMenu(onboarding)
            }
        case .gmail:
            showGmail(onboarding)
            // Sixteen letters that are no one's app password, so Connect is enabled as in the frame.
            onboarding.password = "abcdefghijklmnop"
        case .gmailRefused:
            showGmail(onboarding)
            onboarding.phase = .failed(.googlePassword(looksLikeAppPassword: false))
        case .gmailRefusedAppPassword:
            showGmail(onboarding)
            onboarding.phase = .failed(.googlePassword(looksLikeAppPassword: true))
        case .googleHosted:
            onboarding.choose(.other)
            onboarding.name = name
            onboarding.setEmail("robin@acme.example")
            onboarding.cancelServerSearch()
            // What a lookup of a Google Workspace domain leads to, without the network's answer.
            onboarding.googleHosted = true
            onboarding.fill(ServerInfo(imapHost: "imap.gmail.com", imapPort: 993, smtpHost: "smtp.gmail.com", smtpPort: 465))
        case .microsoft:
            onboarding.choose(.other)
            onboarding.name = name
            // The core knows outlook.com without a lookup.
            onboarding.setEmail(outlookAddress)
        case .microsoftSignIn:
            showMicrosoft(onboarding)
        case .microsoftWaiting:
            showMicrosoft(onboarding)
            onboarding.phase = .waitingForBrowser
        case .microsoftRefused:
            showMicrosoft(onboarding)
            onboarding.phase = .failed(.microsoftRefused(""))
        case .googleFix, .microsoftFix, .welcome:
            // The model opens on the right step: the provider's for the account, or the welcome screen.
            return
        case .switchAppPassword:
            onboarding.useAppPasswordInstead()
            // Sixteen letters that are no one's app password, so Switch is enabled as in the frame.
            onboarding.password = "abcdefghijklmnop"
        case .editServers:
            // The servers and the saved password of an account that has them.
            onboarding.fill(
                ServerInfo(imapHost: "imap.fastmail.example", imapPort: 993, smtpHost: "smtp.fastmail.example", smtpPort: 465))
            onboarding.keepsSavedPassword = true
            onboarding.savedPasswordTask?.cancel()
            onboarding.guessTask?.cancel()
        case .searchByMeaning:
            // The step alone: no account is added and no answer is stored.
            onboarding.onSearchByMeaningChoice = nil
            onboarding.step = .meaning
        }
    }

    /// Open the menu of the IMAP security once the form is in its window.
    ///
    /// - Parameter onboarding: The onboarding model.
    private static func openSecurityMenu(_ onboarding: OnboardingModel) {
        Task { @MainActor in
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(100))
                let anchor: MenuAnchorView? = NSApplication.shared.windows.lazy.filter(\.isVisible).compactMap { window in
                    ImageSizeSnapshotSample.first(
                        MenuAnchorView.self, in: window.contentView, where: { $0.opener == ImapSecurityMenu.opener })
                }.first
                if let anchor {
                    ImapSecurityMenu.toggle(anchor: anchor, current: onboarding.imapSecurity) {
                        onboarding.chooseImapSecurity($0)
                    }
                    return
                }
            }
        }
    }

    /// The Microsoft step with the sample name and address.
    ///
    /// - Parameter onboarding: The onboarding model.
    private static func showMicrosoft(_ onboarding: OnboardingModel) {
        onboarding.choose(.outlook)
        onboarding.name = name
        onboarding.setEmail(outlookAddress)
    }

    /// The Gmail form with the sample name and address.
    ///
    /// - Parameter onboarding: The onboarding model.
    private static func showGmail(_ onboarding: OnboardingModel) {
        onboarding.choose(.gmail)
        onboarding.name = name
        onboarding.setEmail(gmailAddress)
    }
}
