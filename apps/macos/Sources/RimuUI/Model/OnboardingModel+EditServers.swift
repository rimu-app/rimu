import Foundation
import RimuCore

/// Editing the servers of an account that signs in with a password (Figma
/// "Edit servers"): the account form opened from Settings › Accounts, filled
/// in with the account's name, stored servers and user name. The address is
/// fixed, and an empty password field keeps the saved password.
///
/// Save runs the form's usual sequence: the login is checked on the new
/// servers, then the password is stored and `addAccount` updates the
/// account, which keeps its id and its mail. `onAdded` then restarts its
/// live updates and sync. Nothing changes when the check fails.
extension OnboardingModel {
    /// The form's title.
    static let editServersTitle: String = "Edit servers"

    /// What the password field shows while the saved password is kept.
    public static let savedPasswordDots: String = String(repeating: "•", count: 14)

    /// Whether "Edit servers…" is offered for an account: it signs in with a
    /// password and is not Gmail, whose servers are always the same.
    ///
    /// - Parameter account: The account.
    /// - Returns: `true` to offer it.
    public static func canEditServers(of account: AccountInfo) -> Bool {
        switch account.auth {
        case .password:
            return !account.usesLabels
        case .google, .microsoft:
            return false
        }
    }

    /// Find out, off the main thread, whether a password is saved for the
    /// account, so the field may stay empty.
    func checkSavedPassword() {
        let secrets: SecretStore = secretStore
        let address: String = email
        savedPasswordTask = Task { @MainActor [weak self] in
            let saved: Bool = await Background.value { secrets.secret(for: address) != nil }
            guard !Task.isCancelled else {
                return
            }
            self?.keepsSavedPassword = saved
        }
    }

    /// The password to save the servers with: the typed one, else the saved one.
    ///
    /// - Parameter typed: What the field holds.
    /// - Returns: The password, or `nil` when none was typed and none is saved.
    func passwordForServers(typed: String) async -> String? {
        guard FormText.used(typed).isEmpty else {
            return typed
        }
        let secrets: SecretStore = secretStore
        let address: String = email
        return await Background.value { secrets.secret(for: address) }
    }

    /// Cancel: close the window. A check that still runs changes nothing.
    /// Not possible any more once the changes are being saved.
    public func cancelEditingServers() {
        guard editsServers, canCancelEditing else {
            return
        }
        isFinished = true
    }

    /// Whether Cancel can be pressed: always, except while the changes are being saved.
    public var canCancelEditing: Bool {
        switch phase {
        case .editing, .waitingForBrowser, .checking, .failed:
            return true
        case .adding, .added:
            return false
        }
    }

    /// The message under the form for a failed attempt. The wording about
    /// adding an account is left out where one is only being edited.
    ///
    /// - Parameter error: Why the attempt failed.
    /// - Returns: The message.
    public func failureText(_ error: OnboardingError) -> String {
        guard editsServers else {
            return error.text
        }
        switch error {
        case .keychain(let detail), .other(let detail):
            return detail
        case .login, .googlePassword, .googleRefused, .googleUnavailable, .microsoftRefused, .microsoftUnavailable, .network:
            return error.text
        }
    }
}
