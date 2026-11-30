import AppKit
import ShideCore
import SwiftUI

/// The open "Quick reply" (State=Focused, 39:151): a card (radius 10,
/// bg/surface, 1 pt accent/default border and a 3 pt accent ring at 22%)
/// with the context row (only when answering an earlier message), the
/// recipients row, the Markdown body, the attachments and the actions row.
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
                    Task { await model.replyToLatestInstead() }
                }
            }
            QuickReplyRecipientsRow(model: model, quick: quick)
            bodyEditor
            if !quick.compose.draft.attachments.isEmpty {
                ComposeAttachmentsRow(model: quick.compose)
            }
            QuickReplyActionsRow(model: model, quick: quick)
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.accent, lineWidth: 1))
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Palette.accent.opacity(0.22))
                .padding(-3)
        )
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
    /// of the Markdown in the Reading style (14 on a 22 pt line).
    private var bodyEditor: some View {
        let compose: ComposeModel = quick.compose
        return MarkdownEditor(
            text: quick.userText,
            focusAtStart: quick.mode != .forward,
            font: QuickReplyBox.bodyFont,
            lineHeight: QuickReplyBox.bodyLineHeight,
            insertion: compose.pendingInsertion,
            onInsertionHandled: { compose.insertionHandled() },
            onPasteImage: { image in compose.addInlineImage(image) },
            onDropFiles: { inline, attach in
                Task { await compose.drop(inline: inline, attach: attach) }
            },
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
        .frame(height: QuickReplyLayout.bodyHeight(textHeight: textHeight, paneHeight: paneHeight))
    }

    /// The body font: the Reading text style.
    static let bodyFont: NSFont = NSFont.systemFont(ofSize: 14)
    /// The body's line height.
    static let bodyLineHeight: CGFloat = 22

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
        paragraph.minimumLineHeight = bodyLineHeight
        paragraph.maximumLineHeight = bodyLineHeight
        let measured: String = text.hasSuffix("\n") || text.isEmpty ? text + " " : text
        let rect: CGRect = (measured as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: [.font: bodyFont, .paragraphStyle: paragraph])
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
        .frame(height: 16)
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(Palette.inset)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 9, topTrailingRadius: 9, style: .continuous))
    }
}

/// The "Recipients" row (39:152): padding 8/12/8/8, 8 apart, a 1 pt
/// border/subtle bottom line; the mode button, "To" with its chips, "Cc"
/// with chips when there are Cc recipients, the plus that turns into an
/// address input (with the compose suggestions), then "From", the account
/// dot, the sending address and a chevron opening the compose From menu.
struct QuickReplyRecipientsRow: View {
    /// The main window model.
    let model: AppModel
    /// The quick reply.
    let quick: QuickReplyModel
    /// Whether the address input is shown instead of the plus.
    @State private var addingAddress: Bool = false
    /// Whether the address input has the keyboard.
    @FocusState private var inputFocused: Bool

    /// The row.
    var body: some View {
        let compose: ComposeModel = quick.compose
        HStack(spacing: 8) {
            modeButton
            label("To")
            chips(.to)
            if !compose.chips(in: .cc).isEmpty {
                label("Cc")
                chips(.cc)
            }
            if addingAddress || quick.mode == .forward && compose.chips(in: .to).isEmpty {
                TextField("", text: typingBinding)
                    .textFieldStyle(.plain)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(minWidth: 80)
                    .focused($inputFocused)
                    .onSubmit { _ = compose.acceptSuggestion() }
                    .accessibilityLabel("Add a recipient")
            } else {
                IconButtonPlain(icon: .plus, title: "Add a recipient") {
                    addingAddress = true
                    inputFocused = true
                }
            }
            Spacer(minLength: 0)
            label("From")
            fromButton
        }
        .frame(minHeight: 26)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .overlay(alignment: .bottomLeading) {
            if compose.suggester.field == .to && compose.suggester.isShowing {
                SuggestionList(suggester: compose.suggester) { index in
                    compose.suggester.highlight(index)
                    _ = compose.acceptSuggestion()
                }
                .offset(x: 8, y: 4)
                .alignmentGuide(.bottom) { $0[.top] }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let menu = compose.fromMenu {
                QuickReplyFromMenu(quick: quick, menu: menu)
                    .offset(y: 4)
                    .alignmentGuide(.bottom) { $0[.top] }
            }
        }
        .zIndex(1)
        .onAppear {
            if quick.mode == .forward {
                inputFocused = true
            }
        }
    }

    /// The mode button (39:153): bg/inset, radius 6, padding 4/6/4/8, 6
    /// apart: the mode's icon, its label (Body Medium) and a chevron; its
    /// menu lists the three modes.
    private var modeButton: some View {
        Menu {
            ForEach(QuickReplyMode.allCases, id: \.self) { mode in
                Button(mode.label) {
                    Task { await model.setQuickReplyMode(mode) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                IconView(QuickReplyRecipientsRow.icon(for: quick.mode))
                Text(quick.mode.label)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(height: 18)
                IconView(.chevronDown, color: Palette.textTertiary)
            }
            .padding(.top, 4)
            .padding(.bottom, 4)
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .background(Palette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Mode: \(quick.mode.label)")
    }

    /// The From control: the account dot, the sending address (Body) and a
    /// chevron; opens the compose From menu when there is more than one address.
    private var fromButton: some View {
        let compose: ComposeModel = quick.compose
        return Button {
            if compose.fromMenu == nil {
                compose.openFromMenu()
            } else {
                compose.closeFromMenu()
            }
        } label: {
            HStack(spacing: 8) {
                if let index = compose.accounts.firstIndex(where: { $0.id == compose.draft.accountID }) {
                    AccountDot(index: index)
                }
                Text(compose.currentFrom?.email ?? "")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(height: 18)
                IconView(.chevronDown, color: Palette.textTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The address truncates in a narrow pane rather than widening the window.
        .layoutPriority(-1)
        .disabled(!compose.canChooseFrom)
        .accessibilityLabel("From")
    }

    /// A field label ("To", "Cc", "From"): Callout, text/tertiary.
    ///
    /// - Parameter text: The label.
    /// - Returns: The label view.
    private func label(_ text: String) -> some View {
        Text(text)
            .font(Typography.callout)
            .foregroundStyle(Palette.textTertiary)
            .fixedSize()
    }

    /// The chips of one address field.
    ///
    /// - Parameter field: The field.
    /// - Returns: The chips.
    private func chips(_ field: AddressField) -> some View {
        let compose: ComposeModel = quick.compose
        return ForEach(Array(compose.chips(in: field).enumerated()), id: \.offset) { index, chip in
            QuickReplyChip(chip: chip) {
                compose.removeChip(at: index, in: field)
            }
        }
    }

    /// The address being typed in To; a separator finishes it.
    private var typingBinding: Binding<String> {
        let compose: ComposeModel = quick.compose
        return Binding(get: { compose.typing(in: .to) }, set: { compose.setTyping($0, in: .to) })
    }

    /// The icon of a mode.
    ///
    /// - Parameter mode: The mode.
    /// - Returns: Its icon.
    static func icon(for mode: QuickReplyMode) -> Icon {
        switch mode {
        case .reply:
            return .reply
        case .replyAll:
            return .replyAll
        case .forward:
            return .forward
        }
    }
}

/// A recipient as the Figma "Filter chip" (Style=Neutral): bg/inset, radius
/// 6, padding 3/6/3/10, the name (Callout, text/primary), 4 apart from a 12 pt
/// remove icon.
struct QuickReplyChip: View {
    /// The recipient.
    let chip: RecipientChip
    /// Removes it.
    let onRemove: () -> Void

    /// The chip.
    var body: some View {
        HStack(spacing: 4) {
            Text(chip.label)
                .font(Typography.callout)
                .foregroundStyle(chip.isValid ? Palette.textPrimary : Palette.danger)
                .lineLimit(1)
                .frame(height: 16)
            Button(action: onRemove) {
                IconView(.x, size: 12, color: Palette.textTertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(chip.label)")
        }
        .padding(.top, 3)
        .padding(.bottom, 3)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help(chip.entry)
    }
}

/// A bare 16 pt icon that acts as a button (the recipients row's plus).
struct IconButtonPlain: View {
    /// The icon.
    let icon: Icon
    /// The accessibility title.
    let title: String
    /// The action.
    let action: () -> Void

    /// The icon button.
    var body: some View {
        Button(action: action) {
            IconView(icon, color: Palette.textTertiary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// The compose From menu under the box's From line; choosing an address
/// also swaps the signature in the reply's tail.
struct QuickReplyFromMenu: View {
    /// The quick reply.
    let quick: QuickReplyModel
    /// The menu.
    let menu: FromMenu

    /// The compose From menu.
    var body: some View {
        FromMenuView(model: quick.compose, menu: menu) { accountID, email in
            quick.chooseFrom(accountID: accountID, email: email)
        }
    }
}

/// The "Actions" row (39:185): padding 6/8/8/8, 4 apart; attach and image
/// icon buttons, "Signature added on send" (Caption, text/tertiary, 8 from
/// the left) when the sending account has a signature, then the Ghost
/// "Full editor ⌘ O" and the Primary "Send ⌘ Enter".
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
            if quick.showsSignatureNote {
                Text("Signature added on send")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .padding(.leading, 8)
            }
            Spacer(minLength: 0)
            ShideButton(title: "Full editor", shortcut: "⌘ O", kind: .ghost) {
                model.openQuickReplyInFullEditor()
            }
            ShideButton(title: "Send", shortcut: "⌘ Enter", kind: .primary) {
                Task { await model.sendQuickReply() }
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
        .padding(.horizontal, 8)
    }
}
