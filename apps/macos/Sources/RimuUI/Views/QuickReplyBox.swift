import AppKit
import RimuCore
import SwiftUI

/// The open "Quick reply" (State=Focused, 39:151): a card (radius 10,
/// bg/surface, 1 pt accent/default border and a 3 pt accent ring at 22%;
/// after a Send held back by the missing attachment warning a 2 pt
/// status/warning border and a glow, `QuickReplyOutline`)
/// with the context row (only when answering an earlier message), the row
/// about an encrypted original (only when answering one), the recipients row, the Markdown body, the attachments and the actions row.
struct QuickReplyBox: View {
    /// The main window model.
    let model: AppModel
    /// The reader whose conversation it answers.
    let reader: ReaderModel
    /// The quick reply.
    let quick: QuickReplyModel
    /// The reading pane's visible height (the body grows to half of it).
    let paneHeight: CGFloat
    /// The laid-out height of the body text.
    @State private var textHeight: CGFloat = 0
    /// The body's text width.
    @State private var textWidth: CGFloat = 0

    /// The card.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if quick.isEarlier {
                QuickReplyContextRow(text: contextText) {
                    let press: QuickReplyPress = quick.press
                    Task { await model.replyToLatestInstead(of: press) }
                }
            }
            if quick.compose.showsEncryptedOriginalRow {
                QuickReplyEncryptedOriginalRow(
                    isIncluded: quick.compose.sendsEncryptedOriginal, includeTitle: quick.compose.includeOriginalTitle,
                    isFirst: !quick.isEarlier
                ) {
                    Task { await quick.toggleEncryptedOriginal() }
                }
            }
            QuickReplyRecipientsRow(model: model, quick: quick)
            bodyEditor
            if !quick.compose.draft.listedAttachments.isEmpty {
                QuickReplyAttachmentsRow(quick: quick)
            }
            QuickReplyActionsRow(model: model, quick: quick)
        }
        // The rows sit inside the border (1 pt, 2 pt while the missing
        // attachment warning holds a Send back, as in Figma), so the border
        // can be drawn underneath and popovers from the rows cover it.
        .padding(QuickReplyOutline.border(of: quick.compose) == nil ? 1 : 2)
        .modifier(QuickReplyOutline(held: QuickReplyOutline.border(of: quick.compose), effects: quick.compose.heldSendEffects))
        .background(EditorMarker(editor: quick.compose.id))
    }

    /// "Replying to <sender> · <date>" for the answered message.
    private var contextText: String {
        guard let message = reader.state.messages.first(where: { $0.id == quick.targetID })?.message else {
            return ""
        }
        return QuickReplyLayout.context(
            sender: MessageFormatting.sender(of: message, ownAddresses: model.ownAddresses),
            date: MessageFormatting.listDate(message.date))
    }

    /// The body (padding 12/14, from 84 up to half the pane): the user's part
    /// of the Markdown in the shared message editor style.
    private var bodyEditor: some View {
        let compose: ComposeModel = quick.compose
        return MarkdownEditor(
            text: quick.userText,
            focusAtStart: !quick.takesRecipientFirst,
            focusToken: quick.bodyFocusRequests,
            insertion: compose.nextInsertion,
            onInsertionHandled: { compose.insertionHandled($0) },
            imageSizeRequest: compose.imageSizeRequest,
            inlineImage: { compose.inlineImageChip(cid: $0) },
            onToggleImageReduction: { compose.toggleReducesFileSize(cid: $0) },
            imageChipRevision: compose.imageReductionRevision,
            onPasteImage: { image in compose.addInlineImage(image) },
            onPasteHTML: { html in compose.pastedTablesMarkdown(html: html) },
            onInlineImagesUndo: { cids, present in compose.setInlineImages(cids: cids, present: present) },
            images: compose,
            onDropFiles: { inline, attach in compose.takeDrop(inline: inline, attach: attach) },
            vim: model.keymap.usesVimMode ? compose.vim : nil,
            onChange: { text in
                quick.setUserText(text)
                textHeight = QuickReplyBox.textHeight(text, width: textWidth)
            }
        )
        .id(quick.focusRequests)
        .padding(.vertical, QuickReplyLayout.bodyVerticalPadding)
        .padding(.horizontal, 14)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width - 28 }) { width in
            textWidth = width
            textHeight = QuickReplyBox.textHeight(quick.userText, width: width)
        }
        .frame(height: QuickReplyLayout.bodyHeight(textHeight: textHeight, paneHeight: paneHeight, scale: Metrics.factor))
    }

    /// The laid-out height of the body text at a width.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - width: The text width (0 before it is known).
    /// - Returns: The height in points.
    static func textHeight(_ text: String, width: CGFloat) -> CGFloat {
        guard width > 0 else {
            return 0
        }
        let paragraph: NSMutableParagraphStyle = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = Typography.messageEditorLineHeight
        paragraph.maximumLineHeight = Typography.messageEditorLineHeight
        let measured: String = text.hasSuffix("\n") || text.isEmpty ? text + " " : text
        let rect: CGRect = (measured as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: [.font: Typography.messageEditorFont(), .paragraphStyle: paragraph])
        return ceil(rect.height)
    }
}

/// The "Reply context" row (41:199): bg/inset, padding 6/12, 8 apart; the
/// reply icon (text/tertiary), the line (Callout, text/secondary, filling)
/// and "Reply to the latest instead" (Callout, text/accent).
struct QuickReplyContextRow: View {
    /// "Replying to <sender> · <date>".
    let text: String
    /// Answers the newest message instead.
    let onLatest: () -> Void

    /// The row.
    var body: some View {
        HStack(spacing: 8) {
            IconView(.reply, color: Palette.textTertiary)
            Text(text)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Reply to the latest instead", action: onLatest)
                .buttonStyle(.plain)
                .font(Typography.callout)
                .foregroundStyle(Palette.textAccent)
        }
        .frame(height: Metrics.scaled(16))
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(Palette.inset)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 9, topTrailingRadius: 9, style: .continuous))
    }
}

/// The "Actions" row (39:185): padding 6/8/8/8, 4 apart; attach, image and
/// "Discard draft" (trash) icon buttons, the "Add signature" checkbox (8
/// from the left; Figma "Signature checkbox" 570:72024, `SignatureCheckbox`)
/// when the sending account has a signature, or in its place the
/// missing attachment line (`AttachmentWarningLine`), then the Ghost
/// "Full editor ⌘ O" and the Primary "Send ⌘ Enter" ("Send Anyway" after
/// the warning held a Send back).
struct QuickReplyActionsRow: View {
    /// The main window model.
    let model: AppModel
    /// The quick reply.
    let quick: QuickReplyModel

    /// The row.
    var body: some View {
        let compose: ComposeModel = quick.compose
        HStack(spacing: 4) {
            IconButton(icon: .paperclip, title: "Attach Files", tooltip: "Attach files") {
                ComposePanels.chooseFiles(imagesOnly: false) { urls in
                    Task { await compose.attach(urls: urls) }
                }
            }
            IconButton(icon: .image, title: "Insert Image", tooltip: "Insert an image into the text") {
                ComposePanels.chooseFiles(imagesOnly: true) { urls in
                    Task { await compose.insertInlineImages(urls: urls) }
                }
            }
            IconButton(icon: .trash, title: "Discard draft", tooltip: "Discard draft") {
                // Taken at the click: Esc may close the box before the task runs.
                let press: QuickReplyPress = quick.press
                Task { await model.discardQuickReply(press) }
            }
            if let line = compose.bottomEncryptionLine {
                EncryptionLineView(
                    line: line, highlighted: compose.encryption.showsHighlight, inset: 8,
                    onAddKey: { address in Task { await compose.addRecipientKey(for: address, panels: .live) } },
                    onStopEncrypting: { Task { await quick.toggleEncryption() } })
            } else if let line = compose.attachmentWarning.line {
                // The missing attachment line takes the checkbox's place (Figma 530:66821).
                AttachmentWarningLine(text: line, highlighted: compose.attachmentWarning.showsHighlight, inset: 8)
            } else if quick.showsSignatureCheckbox {
                SignatureCheckbox(isOn: quick.addsSignature) { quick.setAddsSignature($0) }
            }
            Spacer(minLength: 0)
            if model.keymap.usesVimMode {
                VimModeLabel(vim: compose.vim)
            }
            RimuButton(title: "Full editor", shortcut: "⌘ O", kind: .ghost) {
                model.openQuickReplyInFullEditor()
            }
            RimuButton(
                title: compose.attachmentWarning.sendTitle, shortcut: ComposeKey.sendLabel(in: model.keymap.preset),
                kind: .primary
            ) {
                let press: QuickReplyPress = quick.press
                Task { await model.sendQuickReply(press) }
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
        .padding(.horizontal, 8)
    }
}
