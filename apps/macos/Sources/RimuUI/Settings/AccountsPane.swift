import RimuCore
import SwiftUI

/// The Accounts pane (Figma 16:1629): the account list (with Add account)
/// and the selected account's details; a Danger banner on top when a
/// removal failed; "No accounts" (Figma 122:9355) without accounts.
struct AccountsPane: View {
    /// The window model.
    let model: AppModel
    /// The selected account's editor, kept while it stays selected.
    @State private var editor: AccountEditor?

    /// The list and the details of the selected account.
    var body: some View {
        SettingsPanel(title: SettingsPane.accounts.title) {
            if let failure = model.settings.removalFailure {
                StatusBanner(content: failure.banner) {
                    Task { await model.retryRemoval() }
                }
            }
            if model.sidebar.accounts.isEmpty {
                NoAccountsView { model.beginOnboarding() }
            } else {
                AccountList(model: model)
                if let editor {
                    AccountDetails(model: model, editor: editor)
                        .id(editor.accountID)
                }
            }
        }
        .onAppear {
            model.settings.validate(accounts: model.sidebar.accounts.map(\.id))
            makeEditor(for: model.settings.selectedAccountID)
        }
        .onChange(of: model.sidebar.accounts.map(\.id)) { _, ids in
            model.settings.validate(accounts: ids)
        }
        .onChange(of: model.settings.selectedAccountID) { _, id in
            makeEditor(for: id)
        }
        .popUpMenuHost(model)
    }

    /// Start editing the selected account (the previous editor saves as its view goes).
    ///
    /// - Parameter accountID: The selected account, if any.
    private func makeEditor(for accountID: Int64?) {
        guard editor?.accountID != accountID else {
            return
        }
        editor = accountID.flatMap { model.accountEditor(for: $0) }
    }
}

/// The account list: 616 wide, radius 10, a 1 pt border/subtle; one row
/// per account, then "Add account".
struct AccountList: View {
    /// The window model.
    let model: AppModel

    /// Rows without gaps.
    var body: some View {
        VStack(spacing: 0) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(spacing: 0) {
                    ForEach(Array(model.sidebar.accounts.enumerated()), id: \.element.id) { index, account in
                        AccountRow(
                            account: account,
                            index: index,
                            status: model.accountStatus(account.id, now: context.date),
                            isSelected: model.settings.selectedAccountID == account.id,
                            onSelect: { model.settings.selectAccount(account.id) }
                        )
                    }
                }
            }
            Button {
                model.beginOnboarding()
            } label: {
                HStack(spacing: 8) {
                    IconView(.plus, size: Metrics.scaled(14))
                        .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                    Text("Add account")
                        .font(Typography.body)
                        .foregroundStyle(Palette.textSecondary)
                        .frame(height: Metrics.scaled(18))
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                .padding(.leading, 12)
                .frame(height: Metrics.scaled(34))
            }
            .buttonStyle(SettingsRowButtonStyle(normal: Palette.window, isSelected: false))
        }
        .frame(width: 616)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }
}

/// An account row: 53 high, padding 10/14/10/12, 10 apart; the account icon,
/// the name (Body Medium) over the subtitle (Caption, text/tertiary), and the
/// status (Caption, text/tertiary, or status/danger). Selected: bg/selected.
struct AccountRow: View {
    /// The account.
    let account: AccountInfo
    /// Its sidebar position (picks its icon).
    let index: Int
    /// The status, if any.
    let status: AccountStatus?
    /// Whether it is selected.
    let isSelected: Bool
    /// Selects it.
    let onSelect: () -> Void

    /// The row.
    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                AccountIconView(index: index)
                VStack(alignment: .leading, spacing: 1) {
                    Text(AccountText.name(of: account))
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Palette.textPrimary)
                        .frame(height: Metrics.scaled(18))
                    Text(AccountText.subtitle(of: account))
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.faintText(isSelected: isSelected))
                        .frame(height: Metrics.scaled(14))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let status {
                    Text(status.text)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(status.isProblem ? Palette.danger : Palette.faintText(isSelected: isSelected))
                }
            }
            .padding(.vertical, 10)
            .padding(.leading, 12)
            .padding(.trailing, 14)
            .frame(height: Metrics.scaled(53))
        }
        .buttonStyle(SettingsRowButtonStyle(normal: Color.clear, isSelected: isSelected))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// The selected account's details, 12 apart (Figma 16:1629, 147:14892): the
/// name as a header, the Label field (300 wide, alone in its row), the Icon picker, Name and Email, the Addresses
/// block, the signature and its options
/// (`SignatureOptionRows`), the Encryption block (`EncryptionBlock`), then Sign in again,
/// Edit servers… (password accounts that are not Gmail) and Remove account…. Notifications per account live in the Notifications pane.
struct AccountDetails: View {
    /// The window model.
    let model: AppModel
    /// The account's editable details.
    @Bindable var editor: AccountEditor
    /// Whether the Label field has the keyboard.
    @FocusState private var labelFocused: Bool
    /// Whether the Name field has the keyboard.
    @FocusState private var nameFocused: Bool

    /// The details.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(headerName.uppercased())
                .font(Typography.section)
                .tracking(Typography.sectionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(height: Metrics.scaled(14))
            if let failure = editor.saveFailure {
                StatusBanner(content: failure.banner) {
                    Task { await editor.retrySave() }
                }
            } else if let failed = model.settings.failedSignatureEdits[editor.accountID] {
                StatusBanner(content: SaveFailure.signature.banner) {
                    Task { await model.retrySignatureChoices(failed, of: editor.accountID) }
                }
            }
            SettingsField(label: "Label") {
                TextField("", text: $editor.label, prompt: Text(editor.labelPrompt).foregroundStyle(Palette.textTertiary))
                    .textFieldStyle(.plain)
                    .focused($labelFocused)
                    .onSubmit { Task { await editor.commitLabel() } }
            }
            .frame(width: Metrics.scaled(300))
            AccountIconField(accountID: editor.accountID)
            HStack(alignment: .top, spacing: 16) {
                SettingsField(label: "Name") {
                    TextField("", text: $editor.displayName)
                        .textFieldStyle(.plain)
                        .focused($nameFocused)
                        .onSubmit { Task { await editor.commitName() } }
                }
                ReadOnlyField(label: "Email", value: editor.email)
            }
            if let account = model.sidebar.accounts.first(where: { $0.id == editor.accountID }) {
                AddressesBlock(model: model, account: account)
            }
            VStack(alignment: .leading, spacing: 6) {
                SettingsFieldLabel(text: "Signature (Markdown)")
                MarkdownEditor(text: editor.signature, focusAtStart: false) { editor.setSignature($0) }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .frame(height: Metrics.scaled(78))
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
            }
            if let account = model.sidebar.accounts.first(where: { $0.id == editor.accountID }) {
                SignatureOptionRows(model: model, accountID: account.id, choices: account.signatureChoices)
            }
            if let account = model.sidebar.accounts.first(where: { $0.id == editor.accountID }) {
                EncryptionBlock(model: model, account: account)
            }
            HStack(spacing: 8) {
                RimuButton(title: "Sign in again", kind: .secondary) {
                    model.beginSignInFix(for: editor.accountID)
                }
                if let account = model.sidebar.accounts.first(where: { $0.id == editor.accountID }),
                    OnboardingModel.canEditServers(of: account)
                {
                    RimuButton(title: "Edit servers…", kind: .secondary) {
                        model.beginEditingServers(of: account.id)
                    }
                }
                RimuButton(title: "Remove account…", kind: .ghost, isDestructive: true, action: removeAccountHook)
            }
        }
        .onChange(of: labelFocused) { _, focused in
            if !focused {
                Task { await editor.commitLabel() }
            }
        }
        .onChange(of: nameFocused) { _, focused in
            if !focused {
                Task { await editor.commitName() }
            }
        }
        .onDisappear {
            Task {
                await editor.commitLabel()
                await editor.commitName()
                await editor.commitSignature()
            }
        }
    }

    /// The header: the account's saved name.
    private var headerName: String {
        model.sidebar.accounts.first { $0.id == editor.accountID }.map(AccountText.name(of:)) ?? editor.email
    }

    /// "Remove account…": open the Remove dialog for this account (Settings
    /// draws it over the whole window; removing happens only on "Remove").
    private func removeAccountHook() {
        model.askToRemove(editor.accountID)
    }
}

/// A labelled field: the label (Callout, text/secondary), 6 below it the
/// 32 pt input (padding 6/10, radius 6, bg/surface, 1 pt border/control,
/// Body text/primary).
struct SettingsField<Input: View>: View {
    /// The label.
    let label: String
    /// The input.
    @ViewBuilder let input: () -> Input

    /// Label over input, filling the width it is given.
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsFieldLabel(text: label)
            input()
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .frame(height: Metrics.scaled(32))
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A field label: Callout, text/secondary.
struct SettingsFieldLabel: View {
    /// The text.
    let text: String

    /// The label.
    var body: some View {
        Text(text)
            .font(Typography.callout)
            .foregroundStyle(Palette.textSecondary)
            .frame(height: Metrics.scaled(16))
    }
}

/// A list row's look in its states (Figma States board, "Account row" and
/// "Add account row"): its own fill normally, bg/hover under the pointer,
/// bg/selected while pressed or selected.
struct SettingsRowButtonStyle: ButtonStyle {
    /// The fill when neither hovered, pressed nor selected.
    let normal: Color
    /// Whether the row is selected.
    let isSelected: Bool

    /// The row.
    ///
    /// - Parameter configuration: The label and pressed state.
    /// - Returns: The styled row.
    func makeBody(configuration: Configuration) -> some View {
        HoverReader { hovering in
            configuration.label
                .background(fill(hovering: hovering, pressed: configuration.isPressed))
                .contentShape(Rectangle())
        }
    }

    /// The fill for a state.
    ///
    /// - Parameters:
    ///   - hovering: Whether the pointer is over the row.
    ///   - pressed: Whether it is pressed.
    /// - Returns: The fill.
    private func fill(hovering: Bool, pressed: Bool) -> Color {
        if pressed || isSelected {
            return Palette.selected
        }
        return hovering ? Palette.hover : normal
    }
}

/// "No accounts" (Figma 122:9355): centred in the panel, 10 apart; a 48 pt
/// bg/inset circle with a 22 pt mail icon, "No accounts" (Headline), and
/// "Add account" (Primary).
struct NoAccountsView: View {
    /// Opens onboarding.
    let onAdd: () -> Void

    /// The empty state, filling the panel below the title (522 pt).
    var body: some View {
        VStack(spacing: 10) {
            IconView(.mail, size: Metrics.scaled(22), color: Palette.textTertiary)
                .frame(width: Metrics.scaled(22), height: Metrics.scaled(22))
                .frame(width: 48, height: 48)
                .background(Palette.inset, in: Circle())
            Text("No accounts")
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .frame(height: Metrics.scaled(18))
            RimuButton(title: "Add account", kind: .primary, action: onAdd)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 522)
    }
}

/// The signature's options under its editor (Figma "Settings · Accounts,
/// signature options with checkboxes"): two fields 14 apart, labelled above
/// like the rest of the pane. "Add signature to" 8 over three checkboxes
/// on one line, 20 apart: "New mail", "Replies" and "Forwards"; then "In
/// replies and forwards" 6 over a pop-up ("After my text", "At the very
/// end"), which is hidden while neither replies nor forwards are signed.
/// Each change is stored at once.
struct SignatureOptionRows: View {
    /// The window model.
    let model: AppModel
    /// The account.
    let accountID: Int64
    /// Its stored choices.
    let choices: SignatureChoices

    /// The two fields.
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsFieldLabel(text: SignatureText.kindsLabel)
                HStack(spacing: 20) {
                    ForEach(DraftKind.allCases, id: \.self) { kind in
                        RimuCheckbox(
                            SignatureText.title(of: kind), label: SignatureText.accessibilityLabel(of: kind),
                            isOn: Binding(
                                get: { choices.isOn(kind) },
                                set: { value in
                                    let id: Int64 = accountID
                                    Task { await model.changeSignatureChoices(of: id) { $0.set(value, for: kind) } }
                                }
                            ))
                    }
                }
            }
            if choices.showsPosition {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsFieldLabel(text: SignatureText.positionRow)
                    PopUpButton(
                        title: SignatureText.title(of: choices.position), dotIndex: nil,
                        isOpen: model.settings.generalMenu?.menu == menu, accessibilityName: menu.accessibilityName
                    ) { model.toggleGeneralMenu(menu) }
                    .popUpMenuAnchor(menu)
                }
            }
        }
    }

    /// The place's pop-up menu for this account.
    private var menu: GeneralMenu {
        .signaturePosition(accountID: accountID)
    }
}
