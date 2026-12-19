import RimuCore
import SwiftUI

/// The "ENCRYPTION" block of an account's details (Figma "Settings ·
/// Accounts, no keys" and "keys"), above the Sign in again row: the Section
/// header, 8 above a bordered list (radius 10, 1 pt border/subtle) drawn as
/// the Addresses list is. Two rows (37 high, padding 9/14/9/12, 8 apart, a
/// 1 pt divider): "PGP key" with the key id in groups of four or "None"
/// (Caption, text/tertiary, filling) and its links (Body Medium,
/// text/accent): "Import…" and "Generate" without a key, "Export Public
/// Key…" and "Remove…" with one; and "S/MIME certificate" with the issuer
/// and end of validity of the Keychain's certificate, or "None in Keychain".
/// 8 under the list (Figma "Settings · Accounts, sign outgoing mail"): the
/// label "Sign outgoing mail", 6 above a pop-up button with the account's
/// choice ("Off", "With S/MIME certificate", "With PGP key"), built as the
/// signature's "In replies and forwards" pop-up is.
struct EncryptionBlock: View {
    /// The window model.
    let model: AppModel
    /// The account.
    let account: AccountInfo
    /// The file panels.
    var panels: KeyPanels = .live

    /// Header and list.
    var body: some View {
        let key: PgpKeyInfo? = model.encryption.keys[account.email]
        VStack(alignment: .leading, spacing: 8) {
            Text("ENCRYPTION")
                .font(Typography.section)
                .tracking(Typography.sectionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(height: Metrics.scaled(14))
            VStack(spacing: 0) {
                EncryptionRow(
                    title: "PGP key", caption: EncryptionText.keyCaption(key),
                    actions: PgpKeyAction.actions(hasKey: key != nil), onAction: perform)
                EncryptionRow(
                    title: "S/MIME certificate",
                    caption: EncryptionText.certificateCaption(model.encryption.certificates[account.email]),
                    actions: [], onAction: perform)
            }
            .frame(width: 616)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
            VStack(alignment: .leading, spacing: 6) {
                SettingsFieldLabel(text: OutgoingSigningText.row)
                PopUpButton(
                    title: OutgoingSigningText.title(of: model.encryption.signing[account.id]), dotIndex: nil,
                    isOpen: model.settings.generalMenu?.menu == signingMenu,
                    accessibilityName: signingMenu.accessibilityName
                ) { model.toggleGeneralMenu(signingMenu) }
                .popUpMenuAnchor(signingMenu)
            }
        }
        // An account added since launch has not been asked about yet.
        .task(id: account.email) {
            if model.encryption.keys[account.email] == nil, model.encryption.certificates[account.email] == nil {
                await model.reloadEncryption()
            }
        }
    }

    /// The "Sign outgoing mail" pop-up menu of this account.
    private var signingMenu: GeneralMenu {
        .signOutgoing(accountID: account.id)
    }

    /// Carry out a link of the "PGP key" row.
    ///
    /// - Parameter action: The link.
    private func perform(_ action: PgpKeyAction) {
        let accountID: Int64 = account.id
        switch action {
        case .importKey:
            Task { await model.importPgpKey(for: accountID, panels: panels) }
        case .generate:
            Task { await model.generatePgpKey(for: accountID) }
        case .exportPublic:
            Task { await model.exportPublicPgpKey(for: accountID, panels: panels) }
        case .remove:
            model.askToRemovePgpKey(for: accountID)
        }
    }
}

/// A link of the "PGP key" row.
enum PgpKeyAction: Equatable, CaseIterable {
    /// "Import…": read a key from a file.
    case importKey
    /// "Generate": make a new key.
    case generate
    /// "Export Public Key…": save the public half.
    case exportPublic
    /// "Remove…": delete the key, after asking.
    case remove

    /// The link's title.
    var title: String {
        switch self {
        case .importKey: return "Import…"
        case .generate: return "Generate"
        case .exportPublic: return "Export Public Key…"
        case .remove: return "Remove…"
        }
    }

    /// The links of the row.
    ///
    /// - Parameter hasKey: Whether the account has a key.
    /// - Returns: The links, leading first.
    static func actions(hasKey: Bool) -> [PgpKeyAction] {
        hasKey ? [.exportPublic, .remove] : [.importKey, .generate]
    }
}

/// One row of the Encryption list.
struct EncryptionRow: View {
    /// The row's name (Body).
    let title: String
    /// What the account has (Caption, text/tertiary).
    let caption: String
    /// The row's links.
    let actions: [PgpKeyAction]
    /// Carries out a link.
    let onAction: (PgpKeyAction) -> Void

    /// The row with its bottom divider.
    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            Text(caption)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(actions, id: \.title) { action in
                Button(action.title) { onAction(action) }
                    .buttonStyle(.plain)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textAccent)
            }
        }
        .padding(.vertical, 9)
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: Metrics.scaled(37))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }
}
