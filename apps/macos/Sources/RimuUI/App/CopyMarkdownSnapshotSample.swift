import Foundation
import RimuCore

/// Development aid for photographing "Copy as Markdown" (Figma "Copy as
/// Markdown"), in the open conversation (`RIMU_SNAPSHOT_KEYS=j`) or the
/// message file's window (`RIMU_SNAPSHOT_MESSAGE_FILE`). The clipboard is
/// left alone.
///
/// - `RIMU_SNAPSHOT_COPY_MARKDOWN=menu` opens the "More" menu of the last message.
/// - `palette` opens the command palette with "markd" typed.
/// - `toast`, `encrypted`, `header` and `failed` show the toast after a
///   message was copied, after a conversation with an encrypted message was,
///   after one encrypted message was, and after a failure (use
///   `RIMU_SNAPSHOT_SETTLE=1`: the first three go after 5 s).
@MainActor
enum CopyMarkdownSnapshotSample {
    /// What can be shown.
    enum State: String, CaseIterable {
        /// The open menu.
        case menu
        /// The command palette with both commands.
        case palette
        /// The toast after a message was copied.
        case toast
        /// The toast after four of five messages were copied.
        case encrypted
        /// The toast after one message that is encrypted was copied.
        case header
        /// The error toast.
        case failed
    }

    /// Show what the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) {
        guard let state = environment["RIMU_SNAPSHOT_COPY_MARKDOWN"].flatMap(State.init(rawValue:)) else {
            return
        }
        switch state {
        case .menu:
            let reader: ReaderModel = model.messageWindows.windows.last?.reader ?? model.activeReader
            if let message = reader.state.messages.last {
                reader.toggleMessageMenu(for: message.id)
            }
        case .palette:
            model.openPalette()
            model.palette.query = "markd"
        case .toast:
            announce(CopiedMarkdown(markdown: "", messages: 1, encrypted: 0), scope: .message(messageId: 0), in: model)
        case .encrypted:
            announce(CopiedMarkdown(markdown: "", messages: 5, encrypted: 1), scope: .conversation(subject: ""), in: model)
        case .header:
            announce(CopiedMarkdown(markdown: "", messages: 1, encrypted: 1), scope: .message(messageId: 0), in: model)
        case .failed:
            model.showFailure(MarkdownCopyText.failed)
        }
    }

    /// Show the toast of a copy.
    ///
    /// - Parameters:
    ///   - copied: What was copied.
    ///   - scope: What was asked for.
    ///   - model: The window model.
    private static func announce(_ copied: CopiedMarkdown, scope: MarkdownScope, in model: AppModel) {
        model.undo.announce(UndoOffer(kind: .copied, label: MarkdownCopyText.done(copied, scope: scope)))
    }
}
