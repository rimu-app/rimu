import Foundation

/// States of the missing attachment warning for snapshot runs (Figma "36 ·
/// Missing attachment warning"), shown in memory without asking the core
/// and without sending anything:
/// `RIMU_SNAPSHOT_ATTACHMENT_WARNING=compose-hint` (a compose window with
/// the frame's text and the line), `compose-refused` (the same after Send:
/// "Send Anyway"), `compose-schedule-refused` (after a Send Later pick:
/// "Schedule Anyway"), `quick-hint` and `quick-refused` (the open
/// conversation's quick reply, in Reply all, with the line, then after
/// Send, the glow held at its peak; run them after keys that open a
/// conversation, e.g. `j`), and `settings` (nothing more: use it with
/// `RIMU_SNAPSHOT_SETTINGS=general` to photograph the switch).
/// `RIMU_SNAPSHOT_REDUCE_MOTION=1` draws a refusal as with the Mac's Reduce
/// Motion on: no shake or glow, the line on its amber background. A still
/// picture cannot show the shake; `compose-refused` photographs the state
/// it leaves.
@MainActor
enum AttachmentWarningSnapshotSample {
    /// Whether Reduce Motion is taken as on for this run, overriding the
    /// Mac's setting; `nil` outside a snapshot run that sets it.
    static var reducesMotion: Bool?
    /// Whether the quick reply's glow stays at its peak (a snapshot run of
    /// this sample), so a picture can show it.
    static var holdsGlow: Bool = false

    /// The word the frames show.
    static let word: String = "attached"

    /// The compose frame's text (Figma 530:66541, 530:66547).
    static let composeMarkdown: String = """
        Hi Anna,

        Thanks, the invoice looks right. Two small things:

        - Can you add the **PO number** (`PO-4471`) to the header?
        - The timesheet says *38.5 h*, the invoice says 38 h.

        The signed timesheet is attached.

        Gleb
        """

    /// The quick reply frame's text (Figma I530:66821;39:183).
    static let quickReplyText: String = "Works for me.\nThe updated roadmap is attached."

    /// Read the overrides the environment sets; call before any window shows.
    ///
    /// - Parameter environment: The process environment.
    static func configure(environment: [String: String]) {
        if environment["RIMU_SNAPSHOT_REDUCE_MOTION"] == "1" {
            reducesMotion = true
        }
        if environment["RIMU_SNAPSHOT_ATTACHMENT_WARNING"] != nil {
            holdsGlow = true
        }
    }

    /// Show the state the environment names.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The app model, its window on screen.
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let state = environment["RIMU_SNAPSHOT_ATTACHMENT_WARNING"] else {
            return
        }
        switch state {
        case "compose-hint", "compose-refused", "compose-schedule-refused":
            guard let compose = openCompose(in: model) else {
                return
            }
            compose.attachmentWarning.show(word)
            try? await Task.sleep(for: .seconds(1))
            switch state {
            case "compose-refused":
                compose.attachmentWarning.refuse(word: word, scheduled: nil)
            case "compose-schedule-refused":
                compose.attachmentWarning.refuse(word: word, scheduled: LaterSnapshotSample.exampleTime())
            default:
                // "compose-hint": the line alone.
                break
            }
        case "quick-hint", "quick-refused":
            await model.openQuickReply(.replyAll)
            guard let quick = model.activeReader.quickReply else {
                return
            }
            quick.setUserText(quickReplyText)
            // The debounced check of the typing above would ask the core: show the word now instead.
            quick.compose.attachmentWarning.checkTask?.cancel()
            quick.compose.attachmentWarning.show(word)
            if state == "quick-refused" {
                try? await Task.sleep(for: .seconds(1))
                quick.compose.attachmentWarning.refuse(word: word, scheduled: nil)
            }
        case "settings":
            // Shown by RIMU_SNAPSHOT_SETTINGS=general; nothing to change.
            return
        default:
            // Any other value: nothing to show.
            return
        }
    }

    /// Open a compose window with the frame's recipient, subject and text,
    /// the preview on as drawn. Nothing is sent; the draft saves itself like
    /// any other (use a copy of the data directory).
    ///
    /// - Parameter model: The window model.
    /// - Returns: The window's draft.
    private static func openCompose(in model: AppModel) -> ComposeModel? {
        model.composeNew()
        guard let compose = model.compose.models.values.first else {
            return nil
        }
        compose.draft.to = "Anna Petrova <anna@example.org>, "
        compose.setSubject("Re: Invoice #2026-114 for November")
        compose.setMarkdown(composeMarkdown)
        _ = compose.handle(.togglePreview)
        compose.attachmentWarning.checkTask?.cancel()
        return compose
    }
}
