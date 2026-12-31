import AppKit
import SwiftUI

/// The menus, built from `MailCommand` so they match the palette and keys:
/// Rimu › Check for Updates… (under About, not in a build from the App Store), File (New Message, Add Account…, and Print… with Print Conversation…, Copy Message as Markdown, Copy Conversation as Markdown, Save Message…, Show Headers and Show Raw Message), Edit › Undo and Redo (which go to the
/// text being edited while one has the keyboard), Find in Message, Find Next and Find Previous, a Message menu and a
/// Mailbox menu. Only shortcuts with Command are menu key equivalents;
/// single-key shortcuts are handled by the main window (so they never take
/// keys from text fields) and appear in the item titles instead.
public struct RimuCommands: Commands {
    /// Opens the core; its model receives the commands.
    let launcher: AppLauncher
    /// The shortcut preset whose keys the menus carry.
    let preset: KeymapPreset

    /// Create the commands.
    ///
    /// - Parameters:
    ///   - launcher: The app's launcher.
    ///   - preset: The shortcut preset in use; pass it from the scene, so a
    ///     change of preset rebuilds the menus.
    public init(launcher: AppLauncher, preset: KeymapPreset = .gmail) {
        self.launcher = launcher
        self.preset = preset
    }

    /// The menus.
    public var body: some Commands {
        CommandGroup(after: .appInfo) {
            if Distribution.current.updatesItself {
                CheckForUpdatesMenuItem()
            }
        }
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
            item(.copyMessageMarkdown)
            item(.copyConversationMarkdown)
            item(.saveMessage)
            item(.saveAllAttachments)
            item(.showHeaders)
            item(.showRawMessage)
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
        CommandGroup(after: .textEditing) {
            item(.findInMessage)
            item(.findNextMatch)
            item(.findPreviousMatch)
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

    /// One menu item for a command.
    ///
    /// - Parameter command: The command.
    /// - Returns: The item.
    private func item(_ command: MailCommand) -> some View {
        MailCommandMenuItem(launcher: launcher, command: command, preset: preset)
    }

    /// "Undo Archived" and similar for the newest action of the history, or plain "Undo".
    private var undoTitle: String {
        guard let label = launcher.model?.undo.newest?.label else {
            return "Undo"
        }
        return "Undo \(label)"
    }

    /// Run a command on the window model, if the core is open (`AppModel.startFromMenu`).
    ///
    /// - Parameter command: The command.
    private func run(_ command: MailCommand) {
        guard let model = launcher.model else {
            return
        }
        model.startFromMenu(command, isARepeat: MenuKeyRepeat.isHeld)
    }
}

/// Tells a held key equivalent from a fresh press or a click on the menu item.
@MainActor
enum MenuKeyRepeat {
    /// Whether the menu item is run by the repeat of a held key.
    static var isHeld: Bool {
        isRepeat(NSApp.currentEvent)
    }

    /// Whether an event is the repeat of a held key.
    ///
    /// - Parameter event: The event the app is handling, if any.
    /// - Returns: `true` for a repeated key press; `false` for every other event.
    static func isRepeat(_ event: NSEvent?) -> Bool {
        // AppKit raises when another kind of event is asked for `isARepeat`.
        guard let event, event.type == .keyDown else {
            return false
        }
        return event.isARepeat
    }
}

/// One menu item for a command: its menu title, its key equivalent in the
/// shortcut preset in use if it has one, disabled with the same rule as
/// everywhere else, and for commands about mail while a compose window has
/// the keyboard (`AppModel.menuEnables`).
struct MailCommandMenuItem: View {
    /// Opens the core; its model receives the command.
    let launcher: AppLauncher
    /// The command.
    let command: MailCommand
    /// The shortcut preset in use.
    let preset: KeymapPreset

    /// The item; "Snooze" is a submenu of the times (`SnoozeSubmenu`), "Unsnooze" a plain item.
    var body: some View {
        if command == .snooze, let model = launcher.model, model.snoozeState.action == .snooze {
            SnoozeSubmenu(model: model)
        } else {
            plain
        }
    }

    /// The plain item.
    @ViewBuilder private var plain: some View {
        let title: String = launcher.model?.currentTitle(of: command) ?? command.title
        let button = Button(command.menuTitle(in: preset, title: title)) {
            guard let model = launcher.model else {
                return
            }
            model.startFromMenu(command, isARepeat: MenuKeyRepeat.isHeld)
        }
        .disabled(!(launcher.model?.menuEnables(command) ?? false))
        if let shortcut = command.menuShortcut(in: preset) {
            button.keyboardShortcut(shortcut)
        } else {
            button
        }
    }
}

/// Message › Snooze: the Snooze menu's times as a submenu, each with its
/// time after the title, then "Pick Date and Time…", which opens the
/// popover in the window. Disabled where Snooze is.
struct SnoozeSubmenu: View {
    /// The window model.
    let model: AppModel

    /// The submenu.
    var body: some View {
        Menu(SnoozeAction.snooze.title) {
            let now: Date = Date()
            ForEach(LaterTimes.snoozeChoices(now: now), id: \.title) { choice in
                Button("\(choice.title)  (\(LaterTimes.label(choice.date, now: now)))") {
                    model.startSnoozing(until: choice.date)
                }
            }
            Divider()
            Button("Pick Date and Time…") {
                model.startPickingSnoozeTime()
            }
        }
        .disabled(!model.menuEnables(.snooze))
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

/// Rimu › Check for Updates…, under About: looks for a new version now.
/// Disabled while a check runs and where the app cannot update itself.
struct CheckForUpdatesMenuItem: View {
    /// The app's updates.
    private let updates: UpdatesModel = .shared

    /// The menu item.
    var body: some View {
        Button("Check for Updates…") {
            updates.check()
        }
        .disabled(!updates.canCheck)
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
