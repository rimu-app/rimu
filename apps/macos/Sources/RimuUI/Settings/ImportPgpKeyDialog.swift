import SwiftUI

/// The Import PGP key dialog (Figma "Settings · Import PGP key,
/// passphrase"), drawn over the Settings window like Add address when the
/// chosen key file is locked: a bg/overlay scrim and a 380 pt panel
/// (padding 20/20/16/20, 12 apart, radius 12, bg/elevated, a 1 pt
/// border/subtle, the Popover shadow): "Import PGP key" (Headline), the
/// Passphrase field, then Cancel (Secondary) and Import (Primary),
/// right-aligned 8 apart. Import stays disabled until something is typed;
/// Return means Import when enabled, Esc means Cancel.
struct ImportPgpKeyDialog: View {
    /// The window model.
    let model: AppModel
    /// The form.
    let form: PgpImportForm
    /// Whether the Passphrase field has the keyboard.
    @FocusState private var passphraseFocused: Bool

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
        .onAppear { passphraseFocused = true }
    }

    /// The panel.
    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import PGP key")
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            SettingsField(label: "Passphrase") {
                SecureField(
                    "", text: Binding(get: { form.passphrase }, set: { model.encryption.importForm?.passphrase = $0 })
                )
                .textFieldStyle(.plain)
                .focused($passphraseFocused)
                .onSubmit(submit)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                RimuButton(title: "Cancel", kind: .secondary) { model.cancelPgpImport() }
                    .keyboardShortcut(.cancelAction)
                RimuButton(title: "Import", kind: .primary, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!form.canImport)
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

    /// Import when enabled (Return, the Import button).
    private func submit() {
        guard form.canImport else {
            return
        }
        Task { await model.submitPgpImport() }
    }
}
