import Foundation
import RimuCore

/// Development snapshots only: `RIMU_SNAPSHOT_ONBOARDING=<state>` opens Add
/// Account in a state of the Figma "Onboarding" frames, with sample values
/// held in memory. Nothing is connected, stored or added.
@MainActor
enum OnboardingSnapshotSample {
    /// The states that can be shown.
    enum State: String, CaseIterable {
        /// The "Other IMAP account" form with the frame's sample address and name.
        case other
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
        /// core's Outlook servers, the Microsoft notice, Connect disabled.
        case microsoft
        /// "Sign in again" for an account that signs in with Google, with
        /// "Use an app password instead" at the bottom left.
        case googleFix = "google-fix"
        /// The form that switches that account to an app password.
        case switchAppPassword = "switch-app-password"
        /// The "Search by meaning" step shown after an account was added.
        case searchByMeaning = "search-by-meaning"
    }

    /// A sample account that signs in with Google; it exists in memory only.
    private static let googleAccount: AccountInfo = AccountInfo(
        id: -1, email: "gleb@gmail.com", username: "gleb@gmail.com", displayName: name, signature: "", canSync: true,
        auth: .google, usesLabels: true, addresses: [])

    /// The sample name of the frames.
    private static let name: String = "Gleb Vodovozov"

    /// Open Add Account in a state.
    ///
    /// - Parameters:
    ///   - state: The state.
    ///   - model: The window model.
    static func show(_ state: State, in model: AppModel) {
        switch state {
        case .other, .gmail, .gmailRefused, .gmailRefusedAppPassword, .googleHosted, .microsoft, .searchByMeaning:
            model.beginOnboarding()
        case .googleFix, .switchAppPassword:
            model.beginSignInFix(account: googleAccount)
        }
        guard let onboarding: OnboardingModel = model.onboarding else {
            return
        }
        switch state {
        case .other:
            onboarding.choose(.other)
            onboarding.name = name
            onboarding.setEmail("gleb@example.org")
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
            onboarding.setEmail("gleb@acme.example")
            // What a lookup of a Google Workspace domain leads to, without the network's answer.
            onboarding.googleHosted = true
            onboarding.fill(ServerInfo(imapHost: "imap.gmail.com", imapPort: 993, smtpHost: "smtp.gmail.com", smtpPort: 465))
        case .microsoft:
            onboarding.choose(.other)
            onboarding.name = name
            // The core's guess and lookup for outlook.com need no network.
            onboarding.setEmail("gleb@outlook.com")
        case .googleFix:
            // The model opens on the Google step for this account.
            return
        case .switchAppPassword:
            onboarding.useAppPasswordInstead()
            // Sixteen letters that are no one's app password, so Switch is enabled as in the frame.
            onboarding.password = "abcdefghijklmnop"        case .searchByMeaning:
            // The step alone: no account is added and no answer is stored.
            onboarding.onSearchByMeaningChoice = nil
            onboarding.step = .meaning
        }
    }

    /// The Gmail form with the sample name and address.
    ///
    /// - Parameter onboarding: The onboarding model.
    private static func showGmail(_ onboarding: OnboardingModel) {
        onboarding.choose(.gmail)
        onboarding.name = name
        onboarding.setEmail("gleb@gmail.com")
    }
}
