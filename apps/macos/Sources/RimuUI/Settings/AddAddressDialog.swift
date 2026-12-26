import SwiftUI

/// The Add address dialog (Figma 147:15096), drawn over the Settings window
/// like Remove account: a bg/overlay scrim and a 380 pt panel (padding
/// 20/20/16/20, 12 apart, radius 12, bg/elevated, a 1 pt border/subtle, the
/// Popover shadow): "Add address to <Account>" (Headline), the Email and
/// Name fields, then Cancel (Secondary) and Add (Primary), right-aligned 8
/// apart. Add stays disabled until the address is valid and new; Return
/// means Add when enabled, Esc means Cancel.
struct AddAddressDialog: View {
    /// The window model.
    let model: AppModel
    /// The form.
    let form: AddAddressForm
    /// Whether the Email field has the keyboard.
    @FocusState private var emailFocused: Bool

    /// Scrim and panel.
    var body: some View {
        ZStack {
            Palette.overlay
                .contentShape(Rectangle())
                .onTapGesture {}
            panel
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAddTraits(.isModal)
        .onAppear { emailFocused = true }
    }

    /// The panel.
    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(form.title)
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            SettingsField(label: "Email") {
                LockableTextField(
                    text: Binding(get: { form.email }, set: { model.settings.addressForm?.setEmail($0) }), isLocked: form.isAdding)
                    .textFieldStyle(.plain)
                    .focused($emailFocused)
                    .onSubmit(submit)
            }
            SettingsField(label: "Name") {
                LockableTextField(
                    text: Binding(get: { form.name }, set: { model.settings.addressForm?.setName($0) }), isLocked: form.isAdding)
                    .textFieldStyle(.plain)
                    .onSubmit(submit)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                RimuButton(title: "Cancel", kind: .secondary) { model.cancelAddAddress() }
                    .keyboardShortcut(.cancelAction)
                RimuButton(title: "Add", kind: .primary, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canAddAddress)
            }
            .padding(.top, 6)
        }
        .padding(.top, 20)
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .frame(width: Metrics.scaled(380), alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .popoverShadow()
    }

    /// Add when enabled (Return, the Add button).
    private func submit() {
        guard model.canAddAddress else {
            return
        }
        Task { await model.submitAddAddress() }
    }
}
