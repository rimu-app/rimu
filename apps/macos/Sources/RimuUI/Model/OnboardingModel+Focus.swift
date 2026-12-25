import Foundation

/// A field of an add-account screen that can have the cursor when the screen opens.
public enum OnboardingFocus: Hashable, Sendable {
    /// The display name.
    case name
    /// The address.
    case email
    /// The password (the form only).
    case password
    /// The IMAP server (the form only).
    case imapHost
    /// The SMTP server (the form only).
    case smtpHost
}

extension OnboardingModel {
    /// The field that has the cursor when the current screen opens: the first
    /// of Name, the address and (on the form) the password that is empty and
    /// can be typed in. The address is fixed while a sign-in is being fixed,
    /// so it is skipped then. While servers are being edited it is the IMAP server.
    ///
    /// - Returns: The field, or `nil` when the screen has no field to fill in.
    public var initialFocus: OnboardingFocus? {
        switch step {
        case .welcome, .meaning:
            return nil
        case .form:
            return editsServers ? .imapHost : firstEmptyIdentityField ?? .password
        case .google, .microsoft:
            return firstEmptyIdentityField
        }
    }

    /// Name when it is empty, else the address when it is empty and editable.
    ///
    /// - Returns: The field, or `nil` when both are filled in or fixed.
    private var firstEmptyIdentityField: OnboardingFocus? {
        if FormText.used(name).isEmpty {
            return .name
        }
        if fixingAccountID == nil && FormText.used(email).isEmpty {
            return .email
        }
        return nil
    }
}
