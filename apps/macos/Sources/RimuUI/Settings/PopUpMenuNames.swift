import SwiftUI

extension GeneralMenu {
    /// The setting's name, as its row shows it: what VoiceOver names the
    /// pop-up button and its open menu.
    var accessibilityName: String {
        switch self {
        case .newMailAccount: return "New mail from"
        case .undoSend: return "Undo send"
        case .quotedMessages: return "Show quoted messages"
        case .replyEditor: return "Reply and forward in"
        case .signaturePosition: return SignatureText.positionRow
        case .signOutgoing: return OutgoingSigningText.row
        case .exportPgpKey: return "Export PGP key"
        case .emailFont: return "Email font"
        case .textSize: return "Email text size"
        case .translateTo: return "Translate to"
        case .addReadLanguage: return "Add language"
        case .addAlwaysLanguage: return "Add language to always translate"
        }
    }
}

extension RuleEditorMenu {
    /// What the rule editor's pop-up button chooses: what VoiceOver names
    /// the button and its open menu.
    var accessibilityName: String {
        switch self {
        case .account: return "Account"
        case .mode: return "Match"
        case .field: return "Condition field"
        case .test: return "Condition test"
        case .action: return "Action"
        case .mailbox: return "Label or folder"
        }
    }
}
