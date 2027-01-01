import SwiftUI

/// Zen compose (Figma 731:197, 731:265): a 640 pt column with the subject
/// (15, tertiary) above the text (SF Pro 18 on a 30 pt line), and a faint
/// footer of shortcuts at 55% opacity. A message that had no recipient when
/// Zen opened has a To line 12 above the subject, and one with an original
/// has its line, or its card, at the bottom of the column (`ZenOriginalView`).
struct ZenComposeView: View {
    /// The draft.
    let model: ComposeModel
    /// The window's field focus.
    var focus: FocusState<ComposeFieldFocus?>.Binding
    /// Changes when the text is to take the keyboard (Tab in the To line).
    var textFocusToken: Int = 0
    /// The shortcut preset in use (the Send key).
    var preset: KeymapPreset = .gmail
    /// Whether the text has Vim mode.
    var usesVimMode: Bool = false
    /// Whether a light-only original is darkened in a dark colour set.
    var darkensLightEmails: Bool = true
    /// Told whether a file drag is over the text (the window shows the drop highlight).
    var onFileDragChange: (@MainActor (Bool) -> Void)?

    /// Column and footer.
    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                column(height: geometry.size.height)
                footer
                    .padding(.bottom, 32)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background(Palette.surface)
        .onAppear {
            if model.zenStartsInRecipients {
                // On the next turn: the fields Zen took the place of let go of the keyboard first.
                DispatchQueue.main.async { focus.wrappedValue = .to }
            }
        }
    }

    /// The To line, the subject, the text and the original.
    ///
    /// - Parameter height: The height of the whole view.
    /// - Returns: The column, in the middle of the space over the footer.
    private func column(height: CGFloat) -> some View {
        let original: ZenOriginal? = model.zenOriginal
        let layout: ZenLayout = ZenLayout(
            height: height, hasRecipientsLine: model.showsRecipientsInZen, hasCard: original == .open)
        return VStack(alignment: .leading, spacing: 0) {
            if model.showsRecipientsInZen {
                recipientsLine
                    .padding(.bottom, 12)
            }
            Text(model.draft.subject.isEmpty ? "No subject" : model.draft.subject)
                .font(.system(size: Typography.size(15)))
                .foregroundStyle(Palette.textTertiary)
                .frame(height: Metrics.scaled(20))
                .padding(.bottom, 28)
            editor
            if let original {
                ZenOriginalView(
                    model: model, original: original, darkensLightEmails: darkensLightEmails,
                    maxHeight: layout.maxCardHeight
                )
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
        }
        .frame(maxWidth: 640)
        .padding(.top, layout.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// "To" in the subject's style and, 10 after it, the address field. One
    /// line of it takes the subject's height, also with chips, which are 2 higher.
    private var recipientsLine: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("To")
                .font(.system(size: Typography.size(15)))
                .foregroundStyle(Palette.textTertiary)
                .frame(height: Metrics.scaled(22))
                .accessibilityHidden(true)
            RecipientField(model: model, field: .to, label: "To", focus: focus)
                .frame(minHeight: Metrics.scaled(22))
        }
        .recipientDragging(model, radius: RecipientPill.radius) { RecipientPill(chip: $0, isLifted: true) }
        .padding(.vertical, -1)
    }

    /// The text.
    private var editor: some View {
        MarkdownEditor(
            text: model.draft.markdown,
            focusAtStart: !model.zenStartsInRecipients,
            startsAtStart: true,
            focusToken: textFocusToken,
            font: Typography.zenEditorFont(),
            lineHeight: Metrics.scaled(30),
            insertion: model.nextInsertion,
            onInsertionHandled: { model.insertionHandled($0) },
            stylesMarkdown: true,
            formatRequest: model.formatRequest,
            imageSizeRequest: model.imageSizeRequest,
            inlineImage: { model.inlineImageChip(cid: $0) },
            onToggleImageReduction: { model.toggleReducesFileSize(cid: $0) },
            imageChipRevision: model.imageReductionRevision,
            onPasteImage: { model.addInlineImage($0) },
            onPasteHTML: { model.pastedTablesMarkdown(html: $0) },
            onInlineImagesUndo: { cids, present in model.setInlineImages(cids: cids, present: present) },
            images: model,
            onDropFiles: { inline, attach in model.takeDrop(inline: inline, attach: attach) },
            onFileDragChange: onFileDragChange,
            acceptsEdits: { model.acceptsEdits },
            vim: usesVimMode ? model.vim : nil,
            vimCursorHeight: Metrics.scaled(24)
        ) { model.setMarkdown($0) }
    }

    /// Vim's mode when that is on, "To …", the word count, the attachments when there are any, "Signed"
    /// when the message will be signed or "Encrypted" when it will be encrypted, and the send, leave Zen and preview keys.
    private var footer: some View {
        HStack(spacing: 16) {
            if usesVimMode {
                VimModeLabel(vim: model.vim, padding: 0)
            }
            Text(model.zenRecipients)
                .help(model.zenRecipientList)
                .accessibilityLabel(model.zenRecipientList)
            Text(model.wordCount == 1 ? "1 word" : "\(model.wordCount) words")
            if let attachments = model.zenAttachments {
                Text(attachments)
            }
            if model.draft.encrypts {
                Text(OutgoingEncryptionText.encrypted)
            } else if model.signing != nil {
                Text(OutgoingSigningText.signed)
            }
            hint(ComposeKey.sendLabel(in: preset), "send")
            hint("⌘ .", "leave Zen")
            hint("⌘ P", "preview")
        }
        .font(Typography.caption)
        .tracking(Typography.captionTracking)
        .foregroundStyle(Palette.textTertiary)
        .opacity(0.55)
    }

    /// A keycap and its action.
    ///
    /// - Parameters:
    ///   - key: The keys.
    ///   - action: What they do.
    /// - Returns: The hint.
    private func hint(_ key: String, _ action: String) -> some View {
        HStack(spacing: 5) {
            Keycap(text: key)
            Text(action)
        }
    }
}
