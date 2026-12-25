import Foundation
import RimuCore

/// How the form's IMAP connection is encrypted. (SMTP has no choice: its
/// port says it, 465 for TLS and STARTTLS on every other.)
extension OnboardingModel {
    /// The IMAP port of a security.
    ///
    /// - Parameter security: The security.
    /// - Returns: 993 for TLS, 143 for STARTTLS.
    static func defaultImapPort(_ security: ImapSecurity) -> UInt16 {
        switch security {
        case .tls:
            return 993
        case .startTls:
            return 143
        }
    }

    /// What a port stands for where nothing else is said, as in the core.
    ///
    /// - Parameter port: The IMAP port.
    /// - Returns: STARTTLS for 143, TLS for every other.
    static func impliedImapSecurity(port: UInt16) -> ImapSecurity {
        port == defaultImapPort(.startTls) ? .startTls : .tls
    }

    /// Choose the security. The port follows when it is the default of the
    /// other one; a port of the user's own stays.
    ///
    /// - Parameter security: The security.
    public func chooseImapSecurity(_ security: ImapSecurity) {
        guard security != imapSecurity else {
            return
        }
        let followsPort: Bool = imapPort == String(Self.defaultImapPort(imapSecurity))
        imapSecurity = security
        if followsPort {
            imapPort = String(Self.defaultImapPort(security))
        }
    }

    /// The port was changed: 993 and 143 choose the security they stand
    /// for, any other port keeps it.
    func imapPortChanged() {
        for security in ImapSecurityMenu.all where imapPort == String(Self.defaultImapPort(security)) {
            imapSecurity = security
        }
    }
}
