import Foundation
import RimuCore

/// The next steps when a key or certificate is missing (Figma "Missing
/// key"): "Add Key…" and "Open Keychain Access" on a message that could not
/// be opened, and "Add Key…" on a signed one there is no key for.
extension AppModel {
    /// Take the next step the note of an unopened message offers.
    ///
    /// - Parameter link: The step.
    func follow(_ link: EncryptionNote.Link) {
        switch link {
        case .addKey(let address):
            openEncryptionSettings(for: address)
        case .openKeychainAccess:
            encryption.awaitsCertificate = true
            environment.openKeychainAccess()
        }
    }

    /// The app came to the front: after "Open Keychain Access" read the
    /// certificates again, and the messages one was missing for.
    func returnedToApp() async {
        guard encryption.awaitsCertificate else {
            return
        }
        encryption.awaitsCertificate = false
        await rereadCredentials()
        relistEncryptedMailInBackground()
        await readUnopenedMailAgain()
    }

    /// Read again the shown messages no key or certificate opened.
    func readUnopenedMailAgain() async {
        for shown in [reader] + conversationTabs.map(\.reader) {
            await shown.readAgain { details in
                if case .noKey = details.encryption {
                    return true
                }
                return false
            }
        }
    }

    /// "Add Key…" in the popover of a signed message: ask for the sender's
    /// public key and check the signature with it. The popover stays open
    /// and shows the outcome.
    ///
    /// - Parameters:
    ///   - address: The sender.
    ///   - messageID: The message.
    ///   - shown: The reader that shows it.
    ///   - panels: The file panels.
    func addSenderKey(for address: String, signing messageID: UInt64, in shown: ReaderModel, panels: KeyPanels) async {
        guard let url = await panels.chooseFile() else {
            return
        }
        guard let bytes = try? await Background.run({ try Data(contentsOf: url) }) else {
            notice = "Could not read the file"
            return
        }
        let service: MailService = self.service
        let outcome: SenderKeyImport
        do {
            outcome = try await Background.run { try service.addSenderPgpKey(bytes: bytes, address: address) }
        } catch {
            notice = "Could not keep the key: \(ErrorText.describe(error))"
            return
        }
        switch outcome {
        case .notAKey:
            notice = "Not a PGP public key"
        case .otherAddress:
            notice = "Not a key for \(address)"
        case .added:
            let missing: SigningStatus = .noKey(from: address)
            for reader in [reader] + conversationTabs.map(\.reader) {
                await reader.readAgain { $0.signing == missing }
            }
            if shown.state.messages.first(where: { $0.id == messageID })?.details?.signing == missing {
                notice = "This message was signed with another key"
            }
        }
    }
}
