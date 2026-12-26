import RimuCore
import SwiftUI

/// The template editor (Figma "Settings · Template editor, fields and
/// files" 560:70846; the "Insert Field" menu 560:70921), drawn over the
/// Settings window like the rule editor: a bg/overlay scrim and a 520 pt
/// panel (padding 20/20/16/20 inside its 1 pt border/subtle, 16 apart,
/// radius 12, bg/elevated, the Popover shadow): the title (Headline), Name,
/// Subject, then "Text" over the text box (radius 6, bg/surface, a 1 pt
/// border/control, padding 10/12; Markdown with the compose styling, fields
/// in text/accent), 6 under it the links "Insert Field" (with a chevron)
/// and "Attach File" 16 apart, 6 under them the files as chips; then the
/// hint (Caption, text/tertiary; a problem in status/danger takes its
/// place) and Cancel (Secondary) and Save (Primary), right-aligned 8 apart.
/// The text box is 190 high and grows with its text, then scrolls. Save
/// stays disabled until there is a name and a text; Return in Name or
/// Subject means Save, Esc means Cancel.
struct TemplateEditorDialog: View {
    /// The text box's height with little text.
    static let minTextHeight: CGFloat = 190
    /// The text box's greatest height without files; more text scrolls.
    static let maxTextHeight: CGFloat = 270
    /// The same with files, whose chips take 56 of the window's height.
    static let maxTextHeightWithFiles: CGFloat = 214
    /// The "Insert Field" menu's width.
    static let fieldMenuWidth: CGFloat = 300

    /// The window model.
    let model: AppModel
    /// The editor.
    @Bindable var editor: TemplateEditorModel
    /// Whether the Name field has the keyboard.
    @FocusState private var nameFocused: Bool
    /// Arrows, Return and Esc while the field menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// The width the text has in its box, once known.
    @State private var textWidth: CGFloat = 0

    /// Scrim and panel, with the open menu over them.
    var body: some View {
        ZStack {
            Palette.overlay
                .contentShape(Rectangle())
                .onTapGesture {}
            panel
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAddTraits(.isModal)
        .overlayPreferenceValue(TemplateFieldLinkBounds.self) { anchor in
            GeometryReader { proxy in
                if editor.showsFieldMenu, let anchor {
                    fieldMenuLayer(link: proxy[anchor])
                }
            }
        }
        .background(WindowReader { keys.window = $0 })
        .onChange(of: editor.showsFieldMenu, initial: true) { _, open in
            if open {
                keys.start { key in handle(key) }
            } else {
                keys.stop()
            }
        }
        .onAppear { nameFocused = true }
        .onDisappear { keys.stop() }
    }

    /// The panel.
    private var panel: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(editor.title)
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            SettingsField(label: "Name") {
                LockableTextField(text: $editor.name, isLocked: editor.isSaving)
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
                    .onSubmit(save)
                    .accessibilityLabel("Name")
            }
            SettingsField(label: "Subject") {
                LockableTextField(text: $editor.subject, isLocked: editor.isSaving)
                    .textFieldStyle(.plain)
                    .onSubmit(save)
                    .accessibilityLabel("Subject")
            }
            textGroup
            Text(editor.problem ?? TemplateText.hint)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(editor.problem == nil ? Palette.textTertiary : Palette.danger)
                .lineLimit(1)
                .frame(height: Metrics.scaled(14))
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                RimuButton(title: "Cancel", kind: .secondary) { model.cancelTemplateEditor() }
                    .keyboardShortcut(.cancelAction)
                RimuButton(title: "Save", kind: .primary, action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!editor.canSave)
            }
            .padding(.top, 6)
        }
        .padding(.top, 21)
        .padding(.horizontal, 21)
        .padding(.bottom, 17)
        .frame(width: Metrics.scaled(520), alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        // One shadow for the panel as a whole, not one per control inside it.
        .compositingGroup()
        .popoverShadow()
    }

    /// "Text" over the text box, the two links and the files, 6 apart.
    private var textGroup: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsFieldLabel(text: "Text")
            MarkdownEditor(
                text: editor.markdown,
                focusAtStart: false,
                focusToken: editor.focusToken,
                insertion: editor.nextInsertion,
                onInsertionHandled: { editor.insertionHandled($0) },
                stylesMarkdown: true,
                acceptsEdits: { !editor.isSaving },
                accessibilityName: "Text"
            ) {
                editor.markdown = $0
            }
            .background(
                GeometryReader { proxy in
                    Color.clear.onChange(of: proxy.size.width, initial: true) { _, width in textWidth = width }
                }
            )
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(height: textBoxHeight)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
            HStack(spacing: 16) {
                Button {
                    editor.toggleFieldMenu()
                } label: {
                    HStack(spacing: 4) {
                        linkText(TemplateText.insertField)
                        IconView(.chevronDown, size: Metrics.scaled(12), color: Palette.textSecondary)
                            .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .anchorPreference(key: TemplateFieldLinkBounds.self, value: .bounds) { $0 }
                .accessibilityLabel(TemplateText.insertField)
                .menuOpenerAccessibility(isOpen: editor.showsFieldMenu)
                Button {
                    ComposePanels.chooseFiles(imagesOnly: false) { urls in
                        Task { await model.attachTemplateFiles(urls: urls) }
                    }
                } label: {
                    linkText(TemplateText.attachFile).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(TemplateText.attachFile)
            }
            if !editor.files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(editor.files, id: \.key) { file in
                            TemplateFileChip(file: file) { editor.removeFile(file.key) }
                        }
                    }
                }
            }
        }
    }

    /// The text box's height: its text's and the padding's, between the
    /// least and the greatest height.
    private var textBoxHeight: CGFloat {
        let limit: CGFloat = editor.files.isEmpty ? Self.maxTextHeight : Self.maxTextHeightWithFiles
        let wanted: CGFloat = QuickReplyBox.textHeight(editor.markdown, width: textWidth) + 20
        return min(max(wanted, Self.minTextHeight), limit)
    }

    /// A link's text: Body Medium in text/accent, 18 high.
    ///
    /// - Parameter title: The words.
    /// - Returns: The text.
    private func linkText(_ title: String) -> some View {
        Text(title)
            .font(Typography.bodyMedium)
            .foregroundStyle(Palette.textAccent)
            .lineLimit(1)
            .frame(height: Metrics.scaled(18))
    }

    /// The click-outside area and the field menu, 4 under its link and 4 to
    /// the left of it.
    ///
    /// - Parameter link: The "Insert Field" link's frame in the window.
    /// - Returns: The layer.
    private func fieldMenuLayer(link: CGRect) -> some View {
        let rows: [TextMenuRow] = Self.menuRows(editor.fieldRows)
        return ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { editor.closeFieldMenu() }
            TextMenuCard(
                rows: rows, highlighted: editor.highlightedField?.rawValue, width: Self.fieldMenuWidth,
                name: TemplateText.insertField,
                onHover: { id in TemplateField(rawValue: id).map(editor.highlightField) },
                onChoose: { id in editor.insertField(TemplateField(rawValue: id)) }
            )
            .offset(x: link.minX - 4, y: Self.menuTop(link: link, rows: rows))
        }
    }

    /// The field menu's top edge: 4 under the link, or above it when the
    /// menu would run past the window's bottom.
    ///
    /// - Parameters:
    ///   - link: The link's frame in the window.
    ///   - rows: The menu's lines.
    ///   - windowHeight: The Settings window's height.
    /// - Returns: The top edge.
    static func menuTop(link: CGRect, rows: [TextMenuRow], windowHeight: CGFloat = 620) -> CGFloat {
        let height: CGFloat = TextMenuCard.height(of: rows)
        let below: CGFloat = link.maxY + 4
        return below + height > windowHeight ? max(link.minY - 4 - height, 0) : below
    }

    /// The field menu's lines: the fields with their examples, a separator
    /// before the sender's.
    ///
    /// - Parameter fields: The editor's field lines.
    /// - Returns: The menu's lines.
    static func menuRows(_ fields: [TemplateFieldMenuRow]) -> [TextMenuRow] {
        fields.flatMap { row -> [TextMenuRow] in
            let item: TextMenuRow = .item(row.field.rawValue, row.field.menuTitle, trailing: row.example.isEmpty ? nil : row.example)
            return row.startsGroup ? [.separator("separator.\(row.field.rawValue)"), item] : [item]
        }
    }

    /// Handle a key while the field menu is open.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the menu takes every one of these keys.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            editor.moveFieldHighlight(by: -1)
        case .down:
            editor.moveFieldHighlight(by: 1)
        case .run:
            editor.insertField()
        case .close:
            editor.closeFieldMenu()
        }
        return true
    }

    /// Save when enabled (Return in a field, the Save button).
    private func save() {
        guard editor.canSave else {
            return
        }
        Task { await model.saveTemplateEditor() }
    }
}

/// The frame of the editor's "Insert Field" link, for its menu.
struct TemplateFieldLinkBounds: PreferenceKey {
    /// No link.
    static let defaultValue: Anchor<CGRect>? = nil

    /// Keep the link.
    ///
    /// - Parameters:
    ///   - value: The link so far.
    ///   - nextValue: Another report of it.
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// A file kept with a template, as the Figma "Attachment" chip (padding
/// 8/12/8/10, 10 apart: a 28 pt type tile, the name in Body Medium and the
/// type and size in Caption; radius 8, bg/surface, a 1 pt border/subtle).
/// Its context menu has "Remove"; Delete removes it while it has the keyboard.
struct TemplateFileChip: View {
    /// The file.
    let file: TemplateFileInfo
    /// Takes the file off the template.
    let onRemove: () -> Void

    /// Whether the chip has the keyboard.
    @FocusState private var focused: Bool

    /// The chip.
    var body: some View {
        HStack(spacing: 10) {
            IconView(file.mime.lowercased().hasPrefix("image/") ? .image : .draft)
                .padding(6)
                .background(Palette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                Text(file.filename)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(18))
                Text(AttachmentFormatting.meta(mime: file.mime, filename: file.filename, size: file.size))
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
            }
        }
        .padding(.vertical, 8)
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(focused ? Palette.accent : Palette.borderSubtle, lineWidth: focused ? 2 : 1)
        )
        .contentShape(Rectangle())
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onDeleteCommand(perform: onRemove)
        .onTapGesture { focused = true }
        .contextMenu {
            Button("Remove", action: onRemove)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Remove", onRemove)
    }
}
