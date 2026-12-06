import Foundation
import RimuCore

/// What the form knows about Microsoft (Figma "Onboarding · Microsoft
/// address"): Outlook.com and Microsoft 365 no longer take a password over
/// IMAP, and Rimu has no sign-in with Microsoft yet.
public enum MicrosoftSetup {
    /// Microsoft's own IMAP hosts, lower case.
    static let imapHosts: Set<String> = ["outlook.office365.com", "outlook.office.com", "imap-mail.outlook.com"]

    /// Host suffixes (with the leading dot) under which every host is Microsoft's.
    static let hostSuffixes: [String] = [".office365.com", ".outlook.com"]

    /// The notice shown in the checks box's place while the IMAP host is Microsoft's.
    public static let notice: String = "Outlook and Microsoft 365 need sign-in with Microsoft, which Rimu doesn’t have yet."

    /// An address whose server guess is Outlook.com's, for filling in the
    /// servers of a domain whose mail turned out to be Microsoft's.
    static let sampleAddress: String = "you@outlook.com"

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

/// Microsoft addresses in the "Other IMAP account" form: the notice and a
/// disabled Connect while the IMAP host is Microsoft's.
extension OnboardingModel {
    /// Whether the notice "Outlook and Microsoft 365 need sign-in with
    /// Microsoft…" shows in the checks box's place, and Connect is disabled:
    /// the IMAP host field holds a Microsoft host, on a form that is not
    /// Gmail's, while adding an account ("Sign in again" has no such notice)
    /// and no attempt is running.
    public var showsMicrosoftNotice: Bool {
        guard step == .form, fixingAccountID == nil, !usesGmailGuide, MicrosoftSetup.isMicrosoftHost(imapHost) else {
            return false
        }
        switch phase {
        case .editing, .failed:
            return true
        case .waitingForBrowser, .checking, .adding, .added:
            return false
        }
    }

    /// Whether Connect can be pressed: nothing is missing, no attempt runs
    /// and the Microsoft notice does not show.
    public var canConnect: Bool {
        connectBlocker == nil && !isBusy && !showsMicrosoftNotice
    }
}
