import Foundation
import RimuCore

/// `mailto:` links: a link opened from another app (Rimu as the Mac's mail
/// app) or clicked in a message opens a compose window with what it names.
extension AppModel {
    /// Open a compose window for a `mailto:` link: To, Cc, Bcc, the subject
    /// and the body as the link gives them, from the account a new message
    /// would be written from (`composeAccount`), with its signature under
    /// the body. Without an account the link is kept and opened once the
    /// first account is added (`openPendingMailtoLinks`).
    ///
    /// - Parameter link: The link's content.
    public func compose(mailto link: MailtoLink) {
        environment.activateApp()
        guard let account = composeAccount else {
            pendingMailtoLinks.append(link)
            return
        }
        let draft: ComposeDraft = ComposeDraft.new(from: account, mailto: link)
        openNow { openCompose(draft, focus: link.to.isEmpty ? .to : .body) }
    }

    /// Open the links that arrived while there was no account (the app was
    /// launched by a link, or has none yet). Does nothing while there still is none.
    public func openPendingMailtoLinks() {
        guard composeAccount != nil, !pendingMailtoLinks.isEmpty else {
            return
        }
        let links: [MailtoLink] = pendingMailtoLinks
        pendingMailtoLinks = []
        for link in links {
            compose(mailto: link)
        }
    }
}

extension ComposeDraft {
    /// A new message that a `mailto:` link asks for.
    ///
    /// - Parameters:
    ///   - account: The sending account.
    ///   - link: The link's content.
    /// - Returns: The draft: addresses joined by ", ", the link's subject,
    ///   and its body followed by the account's signature for new mail.
    public static func new(from account: AccountInfo, mailto link: MailtoLink) -> ComposeDraft {
        ComposeDraft(
            accountID: account.id,
            to: link.to.joined(separator: ", "),
            cc: link.cc.joined(separator: ", "),
            bcc: link.bcc.joined(separator: ", "),
            subject: link.subject,
            markdown: link.body + signatureBlock(account.draftSignature(for: .new).text))
    }
}
