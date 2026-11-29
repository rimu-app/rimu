import ShideCore
import SwiftUI

/// The Accounts pane (Figma 16:1629): the account list (with Add account)
/// and the selected account's details.
struct AccountsPane: View {
    /// The window model.
    let model: AppModel
    /// The selected account's editor, kept while it stays selected.
    @State private var editor: AccountEditor?

    /// The list and the details of the selected account.
    var body: some View {
        SettingsPanel(title: SettingsPane.accounts.title) {
            AccountList(model: model)
            if let editor {
                AccountDetails(model: model, editor: editor)
                    .id(editor.accountID)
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
                    IconView(.plus, size: 14)
                        .frame(width: 14, height: 14)
                    Text("Add account")
                        .font(Typography.body)
                        .foregroundStyle(Palette.textSecondary)
                        .frame(height: 18)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                .padding(.leading, 12)
                .frame(height: 34)
                .background(Palette.window)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 616)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }
}

/// An account row: 53 high, padding 10/14/10/12, 10 apart; the account dot,
/// the name (Body Medium) over the subtitle (Caption, text/tertiary), and the
/// status (Caption, text/tertiary, or status/danger). Selected: bg/selected.
struct AccountRow: View {
    /// The account.
    let account: AccountInfo
    /// Its sidebar position (the dot colour).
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
                AccountDot(index: index)
                VStack(alignment: .leading, spacing: 1) {
                    Text(AccountText.name(of: account))
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Palette.textPrimary)
                        .frame(height: 18)
                    Text(AccountText.subtitle(of: account))
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .frame(height: 14)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let status {
                    Text(status.text)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(status.isProblem ? Palette.danger : Palette.textTertiary)
                }
            }
            .padding(.vertical, 10)
            .padding(.leading, 12)
            .padding(.trailing, 14)
            .frame(height: 53)
            .background(isSelected ? Palette.selected : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// The selected account's details, 12 apart: the name as a header, Display
/// name and Email, the signature, new-mail notifications, then Sign in again
/// and Remove account….
struct AccountDetails: View {
    /// The window model.
    let model: AppModel
    /// The account's editable details.
    @Bindable var editor: AccountEditor
    /// Whether the display name field has the keyboard.
    @FocusState private var nameFocused: Bool

    /// The details.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(headerName.uppercased())
                .font(Typography.section)
                .tracking(Typography.sectionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(height: 14)
            HStack(alignment: .top, spacing: 16) {
                SettingsField(label: "Display name") {
                    TextField("", text: $editor.displayName)
                        .textFieldStyle(.plain)
                        .focused($nameFocused)
                        .onSubmit { Task { await editor.commitName() } }
                }
                SettingsField(label: "Email") {
                    Text(editor.email)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                SettingsFieldLabel(text: "Signature (Markdown)")
                MarkdownEditor(text: editor.signature, focusAtStart: false) { editor.setSignature($0) }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .frame(height: 78)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderStrong, lineWidth: 1))
            }
            SettingsRow(
                title: "New-mail notifications",
                caption: "Banner and dock badge for this account",
                isOn: Binding(
                    get: { model.notificationSettings.notifies(editor.accountID) },
                    set: { value in
                        let id: Int64 = editor.accountID
                        Task { await model.setNotifications(value, for: id) }
                    }
                )
            )
            HStack(spacing: 8) {
                ShideButton(title: "Sign in again", kind: .secondary) {
                    model.beginSignInFix(for: editor.accountID)
                }
                ShideButton(title: "Remove account…", kind: .ghost, isDestructive: true, action: removeAccountHook)
            }
        }
        .onChange(of: nameFocused) { _, focused in
            if !focused {
                Task { await editor.commitName() }
            }
        }
        .onDisappear {
            Task {
                await editor.commitName()
                await editor.commitSignature()
            }
        }
    }

    /// The header: the account's saved name.
    private var headerName: String {
        model.sidebar.accounts.first { $0.id == editor.accountID }.map(AccountText.name(of:)) ?? editor.email
    }

    /// HOOK (Remove account…): the confirmation dialog has no design yet, so
    /// the button does nothing. Once it is designed, confirm and then call
    /// `try await model.removeAccount(editor.accountID)` here.
    private func removeAccountHook() {}
}

/// A labelled field: the label (Callout, text/secondary), 6 below it the
/// 32 pt input (padding 6/10, radius 6, bg/surface, 1 pt border/strong,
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
                .frame(height: 32)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderStrong, lineWidth: 1))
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
            .frame(height: 16)
    }
}
