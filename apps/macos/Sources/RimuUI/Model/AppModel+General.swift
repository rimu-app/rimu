import Foundation
import RimuCore

/// A row of a General pop-up menu.
public struct GeneralMenuRow: Equatable, Sendable {
    /// The label.
    public let title: String
    /// The account's position for its icon; `nil` for a row without one.
    public let dotIndex: Int?
    /// Whether it is the current value (it carries the check).
    public let isCurrent: Bool
    /// A 14 pt icon before the label (a rule's label or folder); `nil` for a row without one.
    public var icon: Icon? = nil
    /// Whether it can be chosen; else it is drawn at 45%.
    public var isEnabled: Bool = true
}

/// Settings › General: the account for new mail, the undo-send delay, the
/// quoted messages shown, the editor for replies and their pop-up menus.
extension AppModel {
    /// The "New mail from" account: the chosen one while it exists, else
    /// the first account. New messages started in a view that spans
    /// accounts are written from it (`composeAccount`).
    public var newMailAccount: AccountInfo? {
        let accounts: [AccountInfo] = sidebar.accounts
        return accounts.first { $0.id == general.newMailAccountID } ?? accounts.first
    }

    /// Whether General shows "New mail from": only with a choice to make.
    public var showsNewMailAccountRow: Bool {
        sidebar.accounts.count >= 2
    }

    /// The rows of a General pop-up menu, in order.
    ///
    /// - Parameter menu: Which menu.
    /// - Returns: The accounts in sidebar order, Off and the delays, the
    ///   levels of quoted messages, the editors for replies, the two places of a signature, the
    ///   reading fonts or text sizes, or languages.
    public func generalMenuRows(_ menu: GeneralMenu) -> [GeneralMenuRow] {
        switch menu {
        case .newMailAccount:
            let current: Int64? = newMailAccount?.id
            return sidebar.accounts.enumerated().map { index, account in
                GeneralMenuRow(title: AccountText.name(of: account), dotIndex: index, isCurrent: account.id == current)
            }
        case .undoSend:
            return GeneralSettings.undoSendChoices.map { seconds in
                GeneralMenuRow(
                    title: GeneralSettings.undoSendTitle(seconds), dotIndex: nil,
                    isCurrent: seconds == general.undoSendSeconds)
            }
        case .quotedMessages:
            return ShownQuotes.allCases.map { shown in
                GeneralMenuRow(title: shown.title, dotIndex: nil, isCurrent: shown == general.shownQuotes)
            }
        case .replyEditor:
            return ReplyEditor.allCases.map { editor in
                GeneralMenuRow(title: editor.title, dotIndex: nil, isCurrent: editor == general.replyEditor)
            }
        case .signaturePosition(let accountID):
            let current: SignaturePosition? = sidebar.accounts.first { $0.id == accountID }?.signatureChoices.position
            return SignatureText.positions.map { position in
                GeneralMenuRow(title: SignatureText.title(of: position), dotIndex: nil, isCurrent: position == current)
            }
        case .signOutgoing(let accountID):
            let current: OutgoingSigning? = encryption.signing[accountID]
            return OutgoingSigningText.choices.map { choice in
                GeneralMenuRow(title: OutgoingSigningText.title(of: choice), dotIndex: nil, isCurrent: choice == current)
            }
        case .exportPgpKey:
            return PgpKeyHalf.allCases.map { GeneralMenuRow(title: $0.title, dotIndex: nil, isCurrent: false) }
        case .emailFont:
            return readingFontMenuRows()
        case .textSize:
            return readingTextSizeMenuRows()
        case .translateTo:
            return translation.targetChoices.map { code in
                GeneralMenuRow(
                    title: TranslationLanguage.name(of: code), dotIndex: nil,
                    isCurrent: code == translation.settings.targetLanguage)
            }
        case .addReadLanguage:
            return translation.addableLanguages.map { code in
                GeneralMenuRow(title: TranslationLanguage.name(of: code), dotIndex: nil, isCurrent: false)
            }
        case .addAlwaysLanguage:
            return translation.addableAlwaysLanguages.map { code in
                GeneralMenuRow(title: TranslationLanguage.name(of: code), dotIndex: nil, isCurrent: false)
            }
        }
    }

    /// Open a General pop-up menu with its current value highlighted, or
    /// close it when it is the open one (a click on its button). Opening
    /// "Email font" reads the installed font families again.
    ///
    /// - Parameter menu: Which menu.
    public func toggleGeneralMenu(_ menu: GeneralMenu) {
        if settings.generalMenu?.menu == menu {
            settings.closeGeneralMenu()
            return
        }
        if menu == .emailFont {
            reading.reloadFontMenuFamilies()
        }
        let rows: [GeneralMenuRow] = generalMenuRows(menu)
        settings.openGeneralMenu(menu, highlighted: rows.firstIndex(where: \.isCurrent) ?? 0)
    }

    /// Move the open menu's highlight (the arrow keys).
    ///
    /// - Parameter delta: +1 for down, -1 for up.
    public func moveGeneralMenuHighlight(by delta: Int) {
        guard let menu = settings.generalMenu?.menu else {
            return
        }
        settings.moveGeneralMenuHighlight(by: delta, count: generalMenuRows(menu).count)
    }

    /// Choose the highlighted row of the open menu (Return).
    public func chooseHighlightedGeneralMenuRow() {
        guard let state = settings.generalMenu else {
            return
        }
        chooseGeneralMenuRow(state.highlighted)
    }

    /// Choose a row of the open menu (a click, Return): store the value and
    /// close the menu. The undo-send delay applies to the next send, the
    /// quoted messages shown to the next message opened, the reply editor to
    /// the next reply or forward.
    ///
    /// - Parameter index: The row.
    public func chooseGeneralMenuRow(_ index: Int) {
        guard let menu = settings.generalMenu?.menu else {
            return
        }
        switch menu {
        case .newMailAccount:
            let accounts: [AccountInfo] = sidebar.accounts
            if accounts.indices.contains(index) {
                general.newMailAccountID = accounts[index].id
            }
        case .undoSend:
            if GeneralSettings.undoSendChoices.indices.contains(index) {
                general.undoSendSeconds = GeneralSettings.undoSendChoices[index]
            }
        case .quotedMessages:
            if ShownQuotes.allCases.indices.contains(index) {
                general.shownQuotes = ShownQuotes.allCases[index]
            }
        case .replyEditor:
            if ReplyEditor.allCases.indices.contains(index) {
                general.replyEditor = ReplyEditor.allCases[index]
            }
        case .signaturePosition(let accountID):
            if SignatureText.positions.indices.contains(index) {
                let position: SignaturePosition = SignatureText.positions[index]
                Task { await changeSignatureChoices(of: accountID) { $0.position = position } }
            }
        case .signOutgoing(let accountID):
            if OutgoingSigningText.choices.indices.contains(index) {
                let choice: OutgoingSigning? = OutgoingSigningText.choices[index]
                Task { await setSignOutgoing(for: accountID, choice) }
            }
        case .exportPgpKey(let accountID):
            if PgpKeyHalf.allCases.indices.contains(index) {
                exportPgpKey(PgpKeyHalf.allCases[index], of: accountID)
            }
        case .emailFont:
            chooseReadingFont(index)
        case .textSize:
            chooseReadingTextSize(index)
        case .translateTo:
            let choices: [String] = translation.targetChoices
            if choices.indices.contains(index) {
                translation.settings.targetLanguage = choices[index]
            }
        case .addReadLanguage:
            let choices: [String] = translation.addableLanguages
            if choices.indices.contains(index) {
                translation.settings.addReadLanguage(choices[index])
            }
        case .addAlwaysLanguage:
            let choices: [String] = translation.addableAlwaysLanguages
            if choices.indices.contains(index) {
                translation.settings.addAlwaysLanguage(choices[index])
            }
        }
        settings.closeGeneralMenu()
    }
}
