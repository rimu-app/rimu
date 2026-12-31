import SwiftUI

/// The Export private key dialog (Figma 763:115846), drawn over the Settings
/// window as the Import PGP key dialog is: a bg/overlay scrim and a 380 pt
/// panel (padding 20/20/16/20, 12 apart, radius 12, bg/elevated, a 1 pt
/// border/subtle, the Popover shadow): "Export private key" (Headline), the
/// Passphrase and Repeat passphrase fields, "Passphrases don’t match"
/// (Caption, status/danger) while they differ, then Cancel (Secondary) and
/// Export (Primary), right-aligned 8 apart. Export stays disabled until both
/// fields have the same passphrase; Return means Export when enabled, Esc
/// means Cancel.
struct ExportPgpKeyDialog: View {
    /// A field of the dialog.
    private enum Field: Hashable {
        /// Passphrase.
        case passphrase
        /// Repeat passphrase.
        case repeated
    }

    /// The window model.
    let model: AppModel
    /// The form.
    let form: PgpExportForm
    /// The field that has the keyboard.
    @FocusState private var focus: Field?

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
        .onAppear { focus = .passphrase }
    }

    /// The panel.
    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export private key")
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            field("Passphrase", \.passphrase, .passphrase) { focus = .repeated }
            field("Repeat passphrase", \.repeated, .repeated, onSubmit: submit)
            if form.showsMismatch {
                Text("Passphrases don’t match")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.danger)
                    .frame(height: Metrics.scaled(14))
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                RimuButton(title: "Cancel", kind: .secondary) { model.cancelPgpExport() }
                    .keyboardShortcut(.cancelAction)
                RimuButton(title: "Export", kind: .primary, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!form.canExport)
            }
            .padding(.top, 6)
        }
        .padding(.top, 20)
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .frame(width: Metrics.scaled(380), alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
    }

    /// A passphrase field.
    ///
    /// - Parameters:
    ///   - label: Its label.
    ///   - path: What it edits.
    ///   - field: Which field it is.
    ///   - onSubmit: What Return in it does.
    /// - Returns: The labelled field.
    private func field(
        _ label: String, _ path: WritableKeyPath<PgpExportForm, String>, _ field: Field, onSubmit: @escaping () -> Void
    ) -> some View {
        SettingsField(label: label) {
            SecureField(
                "", text: Binding(get: { form[keyPath: path] }, set: { model.encryption.exportForm?[keyPath: path] = $0 })
            )
            .textFieldStyle(.plain)
            .focused($focus, equals: field)
            .onSubmit(onSubmit)
            .accessibilityLabel(label)
        }
    }

    /// Export when enabled (Return, the Export button).
    private func submit() {
        guard form.canExport else {
            return
        }
        Task { await model.submitPgpExport() }
    }
}
