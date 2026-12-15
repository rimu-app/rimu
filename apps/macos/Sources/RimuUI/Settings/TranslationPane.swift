import SwiftUI

/// The Translation pane (Figma "Settings · Translation, label above the
/// pop-up"): "Mail is translated on this Mac." (Body, text/secondary), the
/// field "Translate to" (its label 6 over its pop-up button at the pane's
/// left edge, like the fields of Accounts), "LANGUAGES I READ" over a bordered list
/// (radius 10, 1 pt border/subtle) of the languages with "Remove" and the
/// row "Add language" (Body, text/accent), whose menu opens over the row's
/// lower edge (455:54428); "ALWAYS TRANSLATE" over the same kind of list
/// (461:54597); then "DOWNLOADED" over the list of the languages
/// whose models are on this Mac, each with its size (Caption,
/// text/tertiary) and "Remove". Without downloaded languages that section
/// is not shown.
struct TranslationPane: View {
    /// The window model (menus, removal).
    let model: AppModel
    /// The preferences and the downloaded languages.
    let translation: TranslationModel

    /// The pane.
    var body: some View {
        SettingsPanel(title: SettingsPane.translation.title) {
            Text("Mail is translated on this Mac.")
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .frame(height: Metrics.scaled(18))
            VStack(alignment: .leading, spacing: 6) {
                SettingsFieldLabel(text: "Translate to")
                PopUpButton(
                    title: TranslationLanguage.name(of: translation.settings.targetLanguage), dotIndex: nil,
                    isOpen: model.settings.generalMenu?.menu == .translateTo,
                    accessibilityName: GeneralMenu.translateTo.accessibilityName
                ) { model.toggleGeneralMenu(.translateTo) }
                .popUpMenuAnchor(.translateTo)
            }
            section("LANGUAGES I READ")
            readLanguages
            section("ALWAYS TRANSLATE")
            alwaysLanguages
            if !translation.downloaded.isEmpty {
                section("DOWNLOADED")
                downloaded
            }
        }
        .popUpMenuHost(model)
        .task { await translation.loadDownloaded() }
    }

    /// A section label (Section, text/tertiary), 14 high.
    ///
    /// - Parameter title: The label, in capitals.
    /// - Returns: The label.
    private func section(_ title: String) -> some View {
        Text(title)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .frame(height: Metrics.scaled(14))
    }

    /// The languages the user reads, each with "Remove", then "Add
    /// language" (not shown once every language is listed).
    private var readLanguages: some View {
        let codes: [String] = translation.settings.readLanguages
        let canAdd: Bool = !translation.addableLanguages.isEmpty
        return VStack(spacing: 0) {
            ForEach(Array(codes.enumerated()), id: \.element) { index, code in
                TranslationLanguageRow(
                    name: TranslationLanguage.name(of: code), size: nil, isLast: !canAdd && index == codes.count - 1
                ) {
                    translation.settings.removeReadLanguage(code)
                }
            }
            if canAdd {
                AddLanguageRow { model.toggleGeneralMenu(.addReadLanguage) }
                    .popUpMenuAnchor(.addReadLanguage)
            }
        }
        .padding(1)
        .frame(width: 616)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }

    /// The languages that are always translated, each with "Remove", then
    /// "Add language" (not shown once no language is left to add).
    private var alwaysLanguages: some View {
        let codes: [String] = translation.settings.alwaysLanguages
        let canAdd: Bool = !translation.addableAlwaysLanguages.isEmpty
        return VStack(spacing: 0) {
            ForEach(Array(codes.enumerated()), id: \.element) { index, code in
                TranslationLanguageRow(
                    name: TranslationLanguage.name(of: code), size: nil, isLast: !canAdd && index == codes.count - 1
                ) {
                    translation.settings.removeAlwaysLanguage(code)
                }
            }
            if canAdd {
                AddLanguageRow { model.toggleGeneralMenu(.addAlwaysLanguage) }
                    .popUpMenuAnchor(.addAlwaysLanguage)
            }
        }
        .padding(1)
        .frame(width: 616)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }

    /// The downloaded languages, each with its size and "Remove".
    private var downloaded: some View {
        let languages: [DownloadedLanguage] = translation.downloaded
        return VStack(spacing: 0) {
            ForEach(Array(languages.enumerated()), id: \.element.id) { index, language in
                TranslationLanguageRow(
                    name: TranslationLanguage.name(of: language.code),
                    size: "\(TranslationNote.megabytes(language.bytes)) MB", isLast: index == languages.count - 1
                ) {
                    Task { await model.removeDownloadedLanguage(language) }
                }
            }
        }
        .padding(1)
        .frame(width: 616)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }
}

/// A language row of the Translation pane (Figma 455:54410, 455:54420):
/// padding 10/14/10/12, 10 apart, the name (Body, text/primary) filling the
/// row, an optional size (Caption, text/tertiary) and "Remove" (Body
/// Medium, text/accent); a 1 pt border/subtle line under every row but the last.
struct TranslationLanguageRow: View {
    /// The language's name.
    let name: String
    /// Its models' size ("31 MB"), for a downloaded language.
    let size: String?
    /// Whether it is the list's last row (no line under it).
    let isLast: Bool
    /// Removes the language.
    let onRemove: () -> Void

    /// The row.
    var body: some View {
        HStack(spacing: 10) {
            Text(name)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Metrics.scaled(18))
            if let size {
                Text(size)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
            }
            Button(action: onRemove) {
                Text("Remove")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textAccent)
                    .frame(height: Metrics.scaled(18))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(name)")
        }
        .padding(.top, 10)
        .padding(.trailing, 14)
        .padding(.bottom, isLast ? 10 : 11)
        .padding(.leading, 12)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle().fill(Palette.borderSubtle).frame(height: 1)
            }
        }
    }
}

/// The last row of the languages the user reads (Figma 455:54416): "Add
/// language" (Body, text/accent), padding 10/14/10/12, 38 high; a click
/// anywhere on it opens the menu of languages.
struct AddLanguageRow: View {
    /// Opens or closes the menu.
    let action: () -> Void

    /// The row.
    var body: some View {
        Button(action: action) {
            Text("Add language")
                .font(Typography.body)
                .foregroundStyle(Palette.textAccent)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Metrics.scaled(18))
                .padding(.vertical, 10)
                .padding(.trailing, 14)
                .padding(.leading, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
