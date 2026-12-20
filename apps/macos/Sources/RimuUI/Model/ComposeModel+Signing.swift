import Foundation
import RimuCore

/// Whether the draft will be signed (Figma "48 · Signing outgoing mail"):
/// the mark after the From address in the compose window and the quick
/// reply, and "Signed" in Zen's footer. The account chooses to sign and
/// how (Settings › Accounts › "Sign outgoing mail"); a message is signed
/// only when its From address has a certificate or key of that kind.
extension ComposeModel {
    /// Ask the core again how a message from the draft's account and From
    /// address would be signed, and show it. Called when the draft opens,
    /// when its account or From address changes, and by the app when an
    /// account's choice or the user's keys change. The latest call wins.
    public func refreshSigning() {
        let service: MailService = mailService
        let accountID: Int64 = draft.accountID
        let from: String? = draft.fromAddress
        signingTask?.cancel()
        signingTask = Task { [weak self] in
            let signing: OutgoingSigning? =
                (try? await Background.run { try service.signsFrom(accountID: accountID, from: from) }) ?? nil
            guard !Task.isCancelled, let self else {
                return
            }
            // The draft may have moved to another address meanwhile.
            // (Compared byte for byte: two spellings of an accented
            // letter are two addresses.)
            let chosen: [UInt8]? = self.draft.fromAddress.map { Array($0.utf8) }
            if self.draft.accountID == accountID, chosen == from.map({ Array($0.utf8) }) {
                self.signing = signing
            }
        }
    }
}
