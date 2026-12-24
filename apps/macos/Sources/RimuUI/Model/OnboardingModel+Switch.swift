import Foundation
import RimuCore

/// Switching an account that signs in with Google to an app password
/// (Figma "Onboarding · Switch to an app password"): reached from that
/// account's "Sign in again" screen. The account keeps its id, its mail and
/// its search index; only the sign-in method and the Keychain secret change.
///
/// Switch runs the form's usual sequence with the password method: the app
/// password is checked against Gmail's servers, then stored in the Keychain
/// under the account's address (replacing the refresh token), then
/// `addAccount` updates the existing account's sign-in method. If that last
/// step fails the refresh token is put back. `onAdded` then restarts the
/// account's live updates and sync like any fixed sign-in. Google's token is
/// not revoked.
extension OnboardingModel {
    /// The switch form's title.
    static let switchTitle: String = "Switch to an app password"

    /// The switch form's text under the title.
    static let switchSubtitle: String =
        "Your mail and search index stay on this Mac as they are. Only the way Rimu signs in to Gmail changes."

    /// The button on the Google "Sign in again" screen that opens the switch form.
    public static let useAppPasswordTitle: String = "Use an app password instead"

    /// The button on the switch form that returns to the Google step.
    public static let useGoogleSignInTitle: String = "Use Google sign-in instead"

    /// Whether "Use an app password instead" is offered: only when fixing an
    /// account that signs in with Google.
    public var canSwitchToAppPassword: Bool {
        guard fixingAccountID != nil, let fixingAuth else {
            return false
        }
        switch fixingAuth {
        case .google:
            return true
        case .password, .microsoft:
            return false
        }
    }

    /// The form's primary button: "Switch" on the switch form, "Save" while
    /// servers are being edited, "Connect" otherwise.
    public var connectTitle: String {
        if editsServers {
            return "Save"
        }
        return switchingToAppPassword ? "Switch" : "Connect"
    }

    /// What the enabled primary button does, for its help text.
    public var connectHelp: String {
        if editsServers {
            return "Check the servers and save them"
        }
        return switchingToAppPassword ? "Check the app password and switch to it" : "Check the login and add the account"
    }

    /// "Use an app password instead": show the Gmail app-password form for
    /// the account being fixed. Nothing happens while an attempt runs.
    public func useAppPasswordInstead() {
        guard canSwitchToAppPassword, !isBusy, step == .google else {
            return
        }
        switchingToAppPassword = true
        provider = .gmail
        password = ""
        phase = .editing
        step = .form
    }

    /// "Use Google sign-in instead": back to the Google step; the typed
    /// password is cleared. Nothing happens while an attempt runs.
    public func useGoogleSignInInstead() {
        guard switchingToAppPassword, !isBusy else {
            return
        }
        switchingToAppPassword = false
        password = ""
        phase = .editing
        step = .google
    }

    /// Put back the secret a failed switch replaced in the Keychain (or
    /// remove the new one when there was none). A failure here is not shown:
    /// the attempt's own error is, and "Sign in again" stays available.
    ///
    /// - Parameters:
    ///   - secret: The secret that was there before, if any.
    ///   - address: The account's address, the Keychain key.
    func restoreSecret(_ secret: String?, for address: String) async {
        let secrets: SecretStore = secretStore
        _ = try? await Background.run {
            if let secret {
                try secrets.store(secret, for: address)
            } else {
                try secrets.remove(for: address)
            }
        }
    }
}
