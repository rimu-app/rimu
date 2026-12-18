import AppKit
import Foundation

/// Development aid for `RIMU_SNAPSHOT_QUICK_REPLY=<state>`: puts the open
/// conversation's quick reply into one of the Figma "Quick reply · states"
/// (run it after keys that open a conversation, e.g. `j`). Everything stays
/// in memory except what the app itself would do (use a data copy).
@MainActor
enum QuickReplySnapshotSample {
    /// The states that can be shown.
    enum State: String, CaseIterable {
        /// A forward sent without recipients: "Add a recipient".
        case noRecipients = "no-recipients"
        /// The "Couldn't save the draft" toast (shown directly; the core does not fail).
        case saveFailed = "save-failed"
        /// A reply discarded: the box idle and the "Draft discarded" undo bar.
        case discard
        /// A reply with its mode menu open, the arrows on "Reply all".
        case modeMenu = "mode-menu"
        /// A reply with the Figma "Markdown markers" sample text.
        case markers
        /// A new compose window with the same sample text.
        case markersCompose = "markers-compose"
        /// A reply with the address input open after "+", "sa" typed (suggestions from the store).
        case adding
        /// A new compose window with the same text typed in To (suggestions from the store).
        case addingCompose = "adding-compose"
        /// A reply with five more To recipients, wrapping, and the "Cc" link.
        case ccWrap = "cc-wrap"
        /// A reply all with two Cc recipients and one Bcc recipient.
        case ccBcc = "cc-bcc"
        /// A reply with its From menu open.
        case fromMenu = "from-menu"
        /// A forward with text, saved and closed: the idle field shows the draft.
        case savedForward = "saved-forward"
        /// A forward of the open message (its attachments in the box).
        case attachments
        /// A reply all with "Add signature" ticked (Figma 570:71897; needs a signature, see `RIMU_SNAPSHOT_SIGNATURE`).
        case signatureOn = "signature-on"
        /// The same with "Add signature" unticked (Figma 570:72029).
        case signatureOff = "signature-off"
        /// A reply all whose text is typed line by line once the box has
        /// settled: the pane follows, so the Send row stays in view.
        case typing

        /// The state for an environment value.
        ///
        /// - Parameter name: The value.
        init?(name: String) {
            self.init(rawValue: name)
        }
    }

    /// Put the quick reply into a state.
    ///
    /// - Parameters:
    ///   - state: The state.
    ///   - model: The window model.
    static func show(_ state: State, in model: AppModel) async {
        switch state {
        case .noRecipients:
            await model.openQuickReply(.forward)
            model.activeReader.quickReply?.setUserText("Worth a look before Friday.")
            await model.sendQuickReply()
        case .saveFailed:
            await model.openQuickReply(.reply)
            model.activeReader.quickReply?.setUserText("Works for me.")
            model.showErrorToast(.draftNotSaved) {}
        case .discard:
            await model.openQuickReply(.reply)
            model.activeReader.quickReply?.setUserText("Works for me.")
            await model.discardQuickReply()
        case .modeMenu:
            await model.openQuickReply(.reply)
            model.activeReader.quickReply?.toggleModeMenu()
            model.activeReader.quickReply?.moveModeHighlight(by: 1)
        case .markers:
            await model.openQuickReply(.reply)
            model.activeReader.quickReply?.setUserText(markdownSample)
        case .markersCompose:
            model.composeNew()
            model.compose.models.values.first?.setMarkdown(markdownSample)
        case .adding:
            await model.openQuickReply(.reply)
            model.activeReader.quickReply?.openAddressInput(.to)
            model.activeReader.quickReply?.compose.typeAddress(ProcessInfo.processInfo.environment["RIMU_SNAPSHOT_TYPED"] ?? "sa", in: .to)
        case .addingCompose:
            model.composeNew()
            model.compose.models.values.first?.setTyping(ProcessInfo.processInfo.environment["RIMU_SNAPSHOT_TYPED"] ?? "sa", in: .to)
        case .ccWrap:
            await model.openQuickReply(.reply)
            for address: String in ["mira@chen.example", "anna@petrova.studio", "olga@ivanova.example", "andrew@lin.example", "a.koval@work.example"] {
                model.activeReader.quickReply?.compose.typeAddress(address + ",", in: .to)
            }
        case .ccBcc:
            await model.openQuickReply(.replyAll)
            for address: String in ["mira@chen.example", "anna@petrova.studio"] {
                model.activeReader.quickReply?.compose.typeAddress(address + ",", in: .cc)
            }
            model.activeReader.quickReply?.compose.typeAddress("olga@ivanova.example,", in: .bcc)
        case .fromMenu:
            await model.openQuickReply(.reply)
            model.activeReader.quickReply?.compose.openFromMenu()
        case .savedForward:
            await model.openQuickReply(.forward)
            model.activeReader.quickReply?.setUserText("Here is the roadmap Tomás sent, see page 3.")
            model.closeQuickReply()
        case .attachments:
            await model.openQuickReply(.forward)
            model.activeReader.quickReply?.setUserText("Here is the roadmap Tomás sent, see page 3.")
        case .signatureOn, .signatureOff:
            await model.openQuickReply(.replyAll)
            model.activeReader.quickReply?.setUserText(
                "Works for me.\nLet's keep semantic search in v1. I'll update the **roadmap** tonight.")
            model.activeReader.quickReply?.setAddsSignature(state == .signatureOn)
        case .typing:
            await model.openQuickReply(.replyAll)
            // Past the time the pane keeps a just-opened box in view anyway.
            try? await Task.sleep(for: .seconds(ReadingPaneView.focusSettleSeconds + 1))
            for line: Int in 1...typedLineCount {
                type("Line \(line) of the reply.\n")
                try? await Task.sleep(for: .seconds(0.1))
            }
        }
    }

    /// How many lines the `typing` state types.
    static let typedLineCount: Int = 12

    /// Insert text into the quick reply's editor as the keyboard would
    /// (through the text view, so the box measures it and grows).
    ///
    /// - Parameter text: The text.
    private static func type(_ text: String) {
        for window: NSWindow in NSApp.windows where window.isVisible {
            if let editor: NSTextView = editor(in: window.contentView) {
                editor.insertText(text, replacementRange: editor.selectedRange())
                return
            }
        }
    }

    /// The first Markdown editor under a view.
    ///
    /// - Parameter view: The view to search.
    /// - Returns: The editor's text view, or `nil` when there is none.
    private static func editor(in view: NSView?) -> NSTextView? {
        guard let view else {
            return nil
        }
        if let editor = view as? MarkdownEditor.MarkdownTextView {
            return editor
        }
        for child: NSView in view.subviews {
            if let found: NSTextView = editor(in: child) {
                return found
            }
        }
        return nil
    }

    /// The Figma "Markdown markers" sample (173:22421).
    static let markdownSample: String = """
        # Heading
        Some **bold**, *italic* and `code`.
        > A quote
        - A list item
        1. A numbered item
        [A link](https://example.org)
        ![Hours by week](hours-w47.png)
        """
}
