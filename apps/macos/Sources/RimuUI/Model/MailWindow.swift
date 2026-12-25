import Foundation

/// A window that shows mail, as it is from its opening to its closing. What
/// was asked for in one names it, and is over with it: a message window that
/// is closed is still that window, and never stands for the main one, and
/// the main window opened again is another one than before.
enum MailWindow: Hashable, Sendable {
    /// The main window, with its tabs.
    ///
    /// - Parameter closings: How often it was closed before.
    case main(closings: Int)
    /// The message window of a conversation (`MailTab.id`).
    case message(UUID)

    /// Whether it is a message window, open or closed.
    var isMessageWindow: Bool {
        switch self {
        case .main:
            return false
        case .message:
            return true
        }
    }
}

extension AppModel {
    /// The main window, as it is open now.
    var mainWindow: MailWindow {
        .main(closings: mainWindowClosings)
    }

    /// The window with the keyboard, or the main window when that is none of a conversation.
    var windowInFront: MailWindow {
        messageWindows.focused.map { .message($0.id) } ?? mainWindow
    }

    /// The window that shows a conversation, or showed it before it closed.
    ///
    /// - Parameter shown: The conversation's reader.
    /// - Returns: Its message window; the main window for its reading pane and tabs.
    func window(of shown: ReaderModel) -> MailWindow {
        shown.messageWindow.map(MailWindow.message) ?? mainWindow
    }

    /// Whether a window is still open.
    ///
    /// - Parameter window: The window.
    /// - Returns: `false` once it was closed, also when the main window was opened again since.
    func isOpen(_ window: MailWindow) -> Bool {
        switch window {
        case .main:
            return window == mainWindow
        case .message(let id):
            return messageWindows.window(for: id) != nil
        }
    }
}
