import SwiftUI

/// The menus, built from `MailCommand` so they match the palette and keys:
/// File (New Message, Add Account…, and Print… with Print Conversation…), Edit › Undo and Redo (which go to the
/// text being edited while one has the keyboard), a Message menu and a
/// Mailbox menu. Only shortcuts with Command are menu key equivalents;
/// single-key shortcuts are handled by the main window (so they never take
/// keys from text fields) and appear in the item titles instead.
public struct RimuCommands: Commands {
    /// Opens the core; its model receives the commands.
    let launcher: AppLauncher

    /// Create the commands.
    ///
    /// - Parameter launcher: The app's launcher.
    public init(launcher: AppLauncher) {
        self.launcher = launcher
    }

    /// The menus.
    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            SettingsMenuItem()
        }
        CommandGroup(replacing: .newItem) {
            item(.compose)
            item(.addAccount)
        }
        CommandGroup(replacing: .printItem) {
            item(.print)
            item(.printConversation)
        }
        CommandGroup(replacing: .undoRedo) {
            // Never disabled: while a text is being edited the key belongs to
            // that text, whatever the mail undo history holds, and the menu
            // is not rebuilt when the keyboard moves between views.
            Button(undoTitle) {
                switch TextUndoRouter.target(isEditingText: TextUndoRouter.isEditingText) {
                case .text:
                    TextUndoRouter.undoText()
                case .mailActions:
                    run(.undo)
                }
            }
            .keyboardShortcut("z", modifiers: .command)
            Button("Redo") {
                switch TextUndoRouter.target(isEditingText: TextUndoRouter.isEditingText) {
                case .text:
                    TextUndoRouter.redoText()
                case .mailActions:
                    // Mail actions have no redo.
                    break
                }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandMenu("Message") {
            ForEach(MailCommand.allCases.filter { $0.group == .message && $0 != .undo }, id: \.self) { command in
                item(command)
            }
        }
        CommandGroup(before: .windowList) {
            ActivityMenuItem()
            Divider()
        }
        CommandMenu("Mailbox") {
            ForEach(MailCommand.allCases.filter { $0.group == .navigation }, id: \.self) { command in
                item(command)
            }
            Divider()
            item(.openCommandPalette)
        }
    }

    /// One menu item for a command: its menu title, its Command shortcut if
    /// any, disabled with the same rule as everywhere else.
    ///
    /// - Parameter command: The command.
    /// - Returns: The item.
    @ViewBuilder
    private func item(_ command: MailCommand) -> some View {
        let button = Button(command.menuTitle) {
            run(command)
        }
        .disabled(!(launcher.model?.canPerform(command) ?? false))
        if let shortcut = command.menuShortcut {
            button.keyboardShortcut(shortcut)
        } else {
            button
        }
    }

    /// "Undo Archived" and similar for the newest action of the history, or plain "Undo".
    private var undoTitle: String {
        guard let label = launcher.model?.undo.newest?.label else {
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

/// Rimu › Settings… (`⌘,`): opens the Settings window.
struct SettingsMenuItem: View {
    /// Opens windows by scene id.
    @Environment(\.openWindow) private var openWindow: OpenWindowAction

    /// The menu item.
    var body: some View {
        Button("Settings…") {
            openWindow(id: SettingsView.sceneID)
        }
        .keyboardShortcut(",", modifiers: .command)
    }
}

/// Window › Show Activity (`⌥⌘0`): opens the Activity window, or brings it
/// to the front, from any window of the app.
struct ActivityMenuItem: View {
    /// Opens windows by scene id.
    @Environment(\.openWindow) private var openWindow: OpenWindowAction

    /// The menu item.
    var body: some View {
        let command: MailCommand = .showActivity
        let button = Button(command.menuTitle) {
            openWindow(id: ActivityWindow.sceneID)
        }
        if let shortcut = command.menuShortcut {
            button.keyboardShortcut(shortcut)
        } else {
            button
        }
    }
}
