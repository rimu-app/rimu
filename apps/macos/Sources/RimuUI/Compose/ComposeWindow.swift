import RimuCore
import SwiftUI

/// One compose window, after the Figma "Compose" frame: a 52 pt title bar
/// (traffic lights, centred subject, "Saved 09:51" at its right end), the
/// fields, the formatting toolbar, the Markdown source (beside the live
/// preview while Preview is on), and the bottom bar with the "Add signature"
/// checkbox and the Preview, Zen and Send buttons. In Zen mode
/// only a centred column with the subject and the text remains, with a faint
/// footer of shortcuts.
///
/// Keys (handled whatever has focus): `⌘Return` sends, `⌘.` toggles Zen,
/// `⌘P` toggles the preview, Esc hides suggestions or closes the window,
/// arrows/Return/Tab drive the suggestion list; in To, Cc and Bcc Return and
/// Tab also turn a valid typed address into a chip, as does leaving the field.
///
/// Drafts save themselves a second after the last edit and when the window
/// closes, so closing never asks; "Discard draft" deletes it at once (the
/// main window offers undo). Files dropped on the window are attached. A
/// Send held back by the missing attachment warning shakes the window
/// (`AttachmentWarningShake`).
struct ComposeWindow: View {
    /// The draft.
    @Bindable var model: ComposeModel
    /// The registry, told when the window closes.
    let center: ComposeCenter
    /// The shortcut preset in use (the Send key).
    var preset: KeymapPreset = .gmail
    /// Whether a light-only forwarded original is darkened in a dark colour
    /// set (Settings › Appearance › "Darken light emails").
    var darkensLightEmails: Bool = true
    /// The field focus.
    @FocusState private var focus: ComposeFieldFocus?
    /// The window, to close it.
    @State private var windowHandle: WindowHandle = WindowHandle()
    /// Compose keys.
    @State private var keyMonitor: ComposeKeyMonitor = ComposeKeyMonitor()
    /// Whether a file drag is over the editor (the drop highlight shows).
    @State private var isFileDragOver: Bool = false
    /// Places the traffic lights on the 52 pt title row.
    @State private var trafficLights: TrafficLights = TrafficLights.composeWindow()

    /// The window content.
    var body: some View {
        VStack(spacing: 0) {
            ComposeTitleBar(model: model)
            if model.isZen {
                ZenComposeView(model: model, preset: preset, onFileDragChange: { isFileDragOver = $0 })
            } else {
                ComposeFields(model: model, focus: $focus)
                    .zIndex(1)
                ComposeFormattingBar(model: model)
                editorSplit
                if !model.draft.listedAttachments.isEmpty {
                    ComposeAttachmentsRow(model: model)
                }
                Rectangle().fill(Palette.borderSubtle).frame(height: 1)
                ComposeBottomBar(model: model, preset: preset)
            }
        }
        .background(Palette.surface)
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .topLeading) {
            if let menu = model.fromMenu, !model.isZen {
                // A click outside closes the menu; the menu sits under the
                // From line (52 title + 35 row + 1), aligned with the account icon.
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { model.closeFromMenu() }
                    FromMenuView(model: model, menu: menu)
                        .padding(.leading, 86)
                        .padding(.top, 88)
                }
                .ignoresSafeArea(.container, edges: .top)
            }
        }
        .modifier(ComposeTemplatesMenuHost(model: model))
        .overlay {
            // Zen: the drop highlight covers the whole window, inset 24.
            if model.isZen && isFileDragOver {
                ComposeDropHighlight()
                    .padding(24)
                    .allowsHitTesting(false)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .navigationTitle(model.title)
        .background(WindowReader { window in
            windowHandle.window = window
            keyMonitor.window = window
            trafficLights.attach(to: window)
            window?.isMovableByWindowBackground = true
        })
        .onAppear {
            keyMonitor.preset = preset
            keyMonitor.start { key in handle(key) }
            if windowHandle.window?.isKeyWindow == true {
                // It got the keyboard before the notification below was listened to.
                center.windowBecameKey(model.id)
            }
            if model.initialFocus == .to {
                focus = .to
            }
        }
        .onChange(of: preset) { _, chosen in
            keyMonitor.preset = chosen
        }
        .onChange(of: focus) { old, new in
            // An address field that lost the keyboard finishes its entry.
            if let field = old?.addressField, new?.addressField != field {
                model.leaveAddressField(field)
            }
        }
        .onDisappear {
            keyMonitor.stop()
            trafficLights.detach()
            let model: ComposeModel = self.model
            let center: ComposeCenter = self.center
            center.windowLostKeyboard(model.id)
            Task { @MainActor in
                await center.closeWindow(model)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            // The palette's "Insert Template…" writes into the window used last, and the
            // menus' mail commands are off while this window has the keyboard; a panel
            // (choosing files) belongs to it and changes nothing.
            guard let window = note.object as? NSWindow else {
                return
            }
            if window === windowHandle.window {
                center.windowBecameKey(model.id)
            } else if !(window is NSPanel) {
                center.windowLostKeyboard(model.id)
            }
        }
        .modifier(AttachmentWarningShake(warning: model.attachmentWarning, handle: windowHandle))
        .onChange(of: model.phase) { _, phase in
            switch phase {
            case .sent:
                windowHandle.close()
            case .editing, .sending:
                return
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            ComposeDrop.attach(providers, to: model)
        }
        .onChange(of: model.isDiscarded) { _, discarded in
            // Discard closes the window; the main window offers undo.
            if discarded {
                windowHandle.close()
            }
        }
    }

    /// The Markdown source pane and, when Preview is on, the preview pane:
    /// two equal halves, the source with a 1 pt right border/subtle. Off, the
    /// source fills the width. A draft with a quoted original has the
    /// "Forwarded original" card under the text in the source pane (12
    /// below the editor, 16 above the pane's bottom edge); the editor keeps
    /// at least half of the space. Under the card, 12 below it, the
    /// signature shows as read-only text while the core will add it there
    /// (`ComposeModel.signatureAfterOriginal`, `ComposeSignatureText`). An
    /// answer that left an encrypted original out has the note about it in
    /// the card's place (`ComposeEncryptedOriginalBar`).
    private var editorSplit: some View {
        GeometryReader { geometry in
            editorPanes(height: geometry.size.height)
        }
        .frame(maxHeight: .infinity)
        // Render the quoted original for the card, again whenever it changes.
        .task(id: model.draft.quoted?.html) {
            await model.renderQuoted()
        }
        .overlay {
            if isFileDragOver {
                ComposeDropHighlight()
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The source pane and, when Preview is on, the preview pane.
    ///
    /// - Parameter height: The panes' height.
    /// - Returns: The panes side by side.
    private func editorPanes(height: CGFloat) -> some View {
        let hasOriginal: Bool = model.draft.quoted != nil
        let leavesOut: Bool = model.leavesOutEncryptedOriginal
        let signature: String? = model.signatureAfterOriginal
        return HStack(spacing: 0) {
            ComposePane(title: "MARKDOWN", background: Palette.surface, bottomPadding: hasOriginal || leavesOut ? 16 : 0) {
                MarkdownEditor(
                    text: model.draft.markdown,
                    focusAtStart: model.initialFocus == .body,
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
                    onDropFiles: { inline, attach in model.takeDrop(inline: inline, attach: attach) },
                    onFileDragChange: { isFileDragOver = $0 },
                    acceptsEdits: { model.acceptsEdits }
                ) {
                    model.setMarkdown($0)
                }
                if leavesOut {
                    ComposeEncryptedOriginalBar { Task { await model.includeEncryptedOriginal() } }
                }
                if hasOriginal {
                    ComposeForwardedOriginal(
                        model: model, darkensLightEmails: darkensLightEmails,
                        maxHeight: ComposeForwardedOriginal.maxHeight(
                            inPane: height, signatureHeight: ComposeSignatureText.height(of: signature)))
                    if let signature {
                        ComposeSignatureText(text: signature)
                    }
                }
            }
            .overlay(alignment: .trailing) {
                if model.showsPreview {
                    Rectangle().fill(Palette.borderSubtle).frame(width: 1)
                }
            }
            if model.showsPreview {
                ComposePane(title: "PREVIEW", background: Palette.window) {
                    MessageWebView(document: model.previewDocument ?? "", messageID: nil, loader: previewImageLoader)
                }
            }
        }
    }

    /// Serves the preview's `rimu-cid:` images from this draft's inline images only.
    private var previewImageLoader: CIDSchemeHandler.Loader {
        let model: ComposeModel = self.model
        return { _, cid in
            await MainActor.run { model.inlineImage(cid: cid) }
        }
    }

    /// Carry out a compose key. The model is told which address field has
    /// the keyboard, so that Return and Tab finish the address typed there.
    ///
    /// - Parameter key: The key.
    /// - Returns: Whether it was used.
    private func handle(_ key: ComposeKey) -> Bool {
        switch model.handle(key, typingIn: typingField) {
        case .handled:
            return true
        case .ignored:
            return false
        case .close:
            windowHandle.close()
            return true
        }
    }

    /// The address field that has the keyboard, for Return and Tab; `nil`
    /// while an input method is composing in it (its Return and Tab belong
    /// to the input method) and anywhere else.
    private var typingField: AddressField? {
        if let editor = windowHandle.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
            return nil
        }
        return focus?.addressField
    }
}

/// A compose pane: padding 20 top and 24 at the sides (and `bottomPadding`
/// below), a Section-style uppercase header, then the content's views, 12 apart.
struct ComposePane<Content: View>: View {
    /// The header ("MARKDOWN", "PREVIEW").
    let title: String
    /// The pane background.
    let background: Color
    /// The padding under the content.
    var bottomPadding: CGFloat = 0
    /// The content.
    @ViewBuilder let content: () -> Content

    /// Header over content.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(Typography.section)
                .tracking(Typography.sectionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(height: Metrics.scaled(14))
            content()
        }
        .padding(.top, 20)
        .padding(.horizontal, 24)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background)
    }
}

/// The compose title bar (Figma 13:1076; with the draft's status, "Title
/// bar" 570:72161): 52 high, bg/window, a bottom hairline; the traffic
/// lights (drawn by the system), the subject centred (Headline) and, at the
/// right end, 18 from the edge and centred on the bar, the draft's status
/// (Caption): a note about attachments or "Saved 09:51" (text/tertiary).
/// A send or save error shows in the bottom bar, before its buttons
/// (`ComposeBottomBar`); Zen has no bottom bar, so there the error takes
/// the status's place. The two sides are equally wide, at least 90 each, so
/// the title stays centred whatever the status says; a status too long for
/// its side takes a second line.
struct ComposeTitleBar: View {
    /// The draft.
    let model: ComposeModel

    /// The least width of each side of the title.
    static let sideMinWidth: CGFloat = 90

    /// The lights' space, the centred title and the status.
    var body: some View {
        let status: (text: String, color: Color) = self.status
        HStack(spacing: 12) {
            Color.clear
                .frame(minWidth: Self.sideMinWidth, maxWidth: .infinity)
            Text(model.title)
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .layoutPriority(1)
            Text(status.text)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(status.color)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: Self.sideMinWidth, maxWidth: .infinity, alignment: .trailing)
                .accessibilityHidden(status.text.isEmpty)
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .frame(height: Metrics.scaled(52))
        .background(Palette.window)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }

    /// The status's text and colour: a note about attachments
    /// (status/warning) or "Saved 09:51" (text/tertiary; nothing before the
    /// first save); in Zen a send or save error first (status/danger).
    private var status: (text: String, color: Color) {
        let text: String = Self.statusText(
            sendError: model.sendError, saveError: model.saveError, attachmentNotice: model.attachmentNotice,
            savedText: model.savedText, isZen: model.isZen)
        if model.isZen, model.sendError != nil || model.saveError != nil {
            return (text, Palette.danger)
        }
        if model.attachmentNotice != nil {
            return (text, Palette.warning)
        }
        return (text, Palette.textTertiary)
    }

    /// The text of the status: the attachment notice if there is one, else
    /// the saved text. A send or save error is not a status outside Zen: it
    /// shows in the bottom bar (`ComposeBottomBar.errorText`), as does the
    /// missing attachment warning. Zen has no bottom bar, so there an error
    /// comes first.
    ///
    /// - Parameters:
    ///   - sendError: Why the message could not be sent, if it could not.
    ///   - saveError: Why the draft could not be saved, if it could not.
    ///   - attachmentNotice: A note about an attachment, if there is one.
    ///   - savedText: "Saved 09:51" once the draft has been saved.
    ///   - isZen: Whether the window is in Zen, which has no bottom bar.
    /// - Returns: The text to show; empty when there is nothing to say.
    static func statusText(
        sendError: String?, saveError: String?, attachmentNotice: String?, savedText: String?, isZen: Bool
    ) -> String {
        let error: String? = isZen ? ComposeBottomBar.errorText(sendError: sendError, saveError: saveError) : nil
        return error ?? attachmentNotice ?? savedText ?? ""
    }
}

/// The compose bottom bar (Figma "Bottom bar" 570:72198): 50 high, padding
/// 10/16/12/16, 4 pt gap; attach and Markdown icon buttons (Insert Image is
/// in the formatting toolbar, `ComposeFormattingBar`) and Discard draft
/// (trash: closes the window, the main window offers undo), the "Add
/// signature" checkbox 8 after them when the sending account has a
/// signature (`SignatureCheckbox`), or in its place the missing attachment
/// line (`AttachmentWarningLine`), then the Preview toggle, Zen and Send
/// ("Send Anyway" or "Schedule Anyway" after the warning held a Send back),
/// each labelled with its shortcut. A send or save error shows right
/// aligned 8 before those buttons (Caption, status/danger, one line; Figma
/// 583:76340). The draft's status ("Saved 09:51", a note about attachments)
/// is in the title bar (`ComposeTitleBar`).
struct ComposeBottomBar: View {
    /// The draft.
    let model: ComposeModel
    /// The shortcut preset in use (the Send key).
    var preset: KeymapPreset = .gmail

    /// Buttons, the checkbox or the warning line, the error, actions.
    var body: some View {
        HStack(spacing: 4) {
            IconButton(icon: .paperclip, title: "Attach Files", tooltip: "Attach files (or drop them on the window)") {
                ComposePanels.chooseFiles(imagesOnly: false) { urls in
                    Task { await model.attach(urls: urls) }
                }
            }
            IconView(.markdown)
                .padding(6)
                .help("Write in Markdown; ⌘P shows the preview")
            IconButton(icon: .trash, title: "Discard Draft", tooltip: "Discard Draft") {
                Task { await model.discard() }
            }
            if let line = model.attachmentWarning.line {
                AttachmentWarningLine(text: line, highlighted: model.attachmentWarning.showsHighlight, inset: 6)
            } else if model.showsSignatureCheckbox {
                SignatureCheckbox(isOn: model.addsSignature) { model.setAddsSignature($0) }
            }
            Spacer(minLength: 8)
            if model.phase == .sending {
                ProgressView().controlSize(.small)
            }
            if let error = Self.errorText(sendError: model.sendError, saveError: model.saveError) {
                Text(error)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.danger)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(error)
                    .padding(.trailing, 4)
                    .layoutPriority(-2)
            }
            RimuButton(title: "Preview", shortcut: "⌘ P", kind: .ghost, isSelected: model.showsPreview) {
                _ = model.handle(.togglePreview)
            }
            RimuButton(title: "Zen", shortcut: "⌘ .", kind: .ghost) {
                model.toggleZen()
            }
            RimuButton(title: model.attachmentWarning.sendTitle, shortcut: ComposeKey.sendLabel(in: preset), kind: .primary) {
                _ = model.handle(.send)
            }
            .disabled(model.phase != .editing)
            SendLaterButton(model: model)
        }
        .padding(.top, 10)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .frame(height: Metrics.scaled(50))
    }

    /// The error shown before the bar's buttons: the send error, else the
    /// save error.
    ///
    /// - Parameters:
    ///   - sendError: Why the message could not be sent, if it could not.
    ///   - saveError: Why the draft could not be saved, if it could not.
    /// - Returns: The text to show, or `nil` when nothing went wrong.
    static func errorText(sendError: String?, saveError: String?) -> String? {
        sendError ?? saveError
    }
}

/// Zen compose: a 640 pt column with the subject (15, tertiary) above the text
/// (SF Pro 18 on a 30 pt line), and a faint footer of shortcuts at 55% opacity.
struct ZenComposeView: View {
    /// The draft.
    let model: ComposeModel
    /// The shortcut preset in use (the Send key).
    var preset: KeymapPreset = .gmail
    /// Told whether a file drag is over the text (the window shows the drop highlight).
    var onFileDragChange: (@MainActor (Bool) -> Void)?

    /// Column and footer.
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 28) {
                Text(model.draft.subject.isEmpty ? "No subject" : model.draft.subject)
                    .font(.system(size: Typography.size(15)))
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(20))
                MarkdownEditor(
                    text: model.draft.markdown,
                    focusAtStart: true,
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
                    onDropFiles: { inline, attach in model.takeDrop(inline: inline, attach: attach) },
                    onFileDragChange: onFileDragChange,
                    acceptsEdits: { model.acceptsEdits }
                ) { model.setMarkdown($0) }
            }
            .frame(maxWidth: 640)
            .padding(.top, 98)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            footer
                .padding(.bottom, 32)
        }
        .background(Palette.surface)
    }

    /// "To …", the word count, "Signed" when the message will be signed,
    /// and the send, leave Zen and preview keys.
    private var footer: some View {
        HStack(spacing: 16) {
            Text(recipients)
            Text(model.wordCount == 1 ? "1 word" : "\(model.wordCount) words")
            if model.signing != nil {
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

    /// "To Anna Petrova" from the first chip, or "No recipients".
    private var recipients: String {
        guard let first = model.chips(in: .to).first else {
            return "No recipients"
        }
        let more: Int = model.chips(in: .to).count - 1
        return more > 0 ? "To \(first.label) +\(more)" : "To \(first.label)"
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

/// The scene content for a compose window id: the draft's window, or nothing
/// (closing itself) when the draft is gone, for example a window restored at launch.
public struct ComposeRoot: View {
    /// The app's launcher, which owns the window model.
    let launcher: AppLauncher
    /// The compose window id.
    let id: UUID?
    /// Closes this window.
    @Environment(\.dismiss) private var dismiss: DismissAction

    /// Create the root.
    ///
    /// - Parameters:
    ///   - launcher: The app's launcher.
    ///   - id: The window id.
    public init(launcher: AppLauncher, id: UUID?) {
        self.launcher = launcher
        self.id = id
    }

    /// The compose window or an empty view that closes itself.
    public var body: some View {
        if let id, let app = launcher.model, let model = app.compose.model(for: id) {
            ComposeWindow(
                model: model, center: app.compose, preset: app.keymap.preset,
                darkensLightEmails: app.appearance.darkensLightEmails
            )
                .tint(Palette.accent)
        } else {
            Color.clear
                .frame(width: 1, height: 1)
                .onAppear { dismiss() }
        }
    }
}

/// The Figma "Drop target" (compose, dropping files): over the editor, inset
/// 8; accent/soft with a 2 pt dashed (6/5) accent/default border, radius 10;
/// a centred paperclip and "Drop to add" (Body Medium, text/accent), 8 apart.
struct ComposeDropHighlight: View {
    /// The highlight.
    var body: some View {
        HStack(spacing: 8) {
            IconView(.paperclip, color: Palette.textAccent)
                .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
            Text("Drop to add")
                .font(Typography.bodyMedium)
                .foregroundStyle(Palette.textAccent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
        )
    }
}
