import SwiftUI

/// Menu commands: New Message (Cmd+N), Undo (Cmd+Z) and Sync Now (Cmd+R).
///
/// Single-key shortcuts (j, k, e, …) are handled by the main window, not the
/// menu, so they never steal keys from text fields. A seam for the command
/// palette.
public struct ShideCommands: Commands {
    /// Opens the core; its model receives the commands.
    let launcher: AppLauncher

    /// Create the commands.
    ///
    /// - Parameter launcher: The app's launcher.
    public init(launcher: AppLauncher) {
        self.launcher = launcher
    }

    /// The Undo item (replacing Edit › Undo/Redo) and a Mailbox menu.
    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") {
                run(.compose)
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!(launcher.model?.canPerform(.compose) ?? false))
        }
        CommandGroup(replacing: .undoRedo) {
            Button(undoTitle) {
                run(.undo)
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!(launcher.model?.canPerform(.undo) ?? false))
        }
        CommandMenu("Mailbox") {
            Button("Sync Now") {
                run(.sync)
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!(launcher.model?.canPerform(.sync) ?? false))
        }
    }

    /// "Undo Archived" and similar, or plain "Undo".
    private var undoTitle: String {
        guard let label = launcher.model?.undo.offer?.label else {
            return "Undo"
        }
        return "Undo \(label)"
    }

    /// Run a command on the window model, if the core is open.
    ///
    /// - Parameter command: The command.
    private func run(_ command: MailCommand) {
        guard let model = launcher.model else {
            return
        }
        Task { await model.perform(command) }
    }
}
