import Foundation

/// What the guided Gmail sign-in knows about Google: which IMAP hosts are
/// Google's, the pages that make an app password, and the guide's texts
/// (Figma "Onboarding · Gmail app password").
public enum GmailSetup {
    /// The welcome screen's Gmail button (Figma "Onboarding · Add account, app password named").
    static let buttonTitle: String = "Gmail with an app password"

    /// Google's IMAP hosts, lower case.
    static let imapHosts: Set<String> = ["imap.gmail.com", "imap.googlemail.com"]

    /// Google's page that creates app passwords.
    public static let appPasswordsURL: String = "https://myaccount.google.com/apppasswords"

    /// Google's page that turns on 2-Step Verification.
    public static let twoStepVerificationURL: String = "https://myaccount.google.com/signinoptions/two-step-verification"

    /// The guide's three steps, in order.
    public static let steps: [String] = [
        "Turn on 2-Step Verification for your Google account, if it is not on yet.",
        "Create an app password and name it Rimu. Google shows 16 letters.",
        "Paste them into App password. Spaces do not matter.",
    ]

    /// The line under the guide's buttons: the servers the Gmail form uses.
    public static let serversCaption: String = "Servers are set for you: imap.gmail.com · 993 and smtp.gmail.com · 465."

    /// The Gmail form's text under the title.
    public static let subtitle: String =
        "Gmail signs in with an app password: 16 letters that Google makes for Rimu. "
        + "Your normal Google password does not work here."

    /// The notice shown when another domain's mail turns out to be Google's.
    public static let hostedNotice: String = "Google needs an app password here, not your Google password."

    /// Whether an IMAP host is one of Google's.
    ///
    /// - Parameter host: The host as typed or stored (any case, spaces around it ignored).
    /// - Returns: `true` for imap.gmail.com and imap.googlemail.com.
    public static func isGoogleHost(_ host: String) -> Bool {
        imapHosts.contains(FormText.used(host).lowercased())
    }
}
