import AppKit
import Carbon
import XCTest

@testable import RimuUI

/// A mail window with its keys, as `KeyCommands` sets it up.
@MainActor
final class KeyWindow {
    /// The window.
    let window: NSWindow = KeyPresses.makeWindow()
    /// Its monitor.
    let monitor: KeyCommandMonitor = KeyCommandMonitor()
    /// Says whose the text is, as the reply box does.
    let marker: EditorMarkerView = EditorMarkerView(editor: UUID())
    /// The text that stands for the reply box's.
    let text: NSTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
    /// The tasks of the commands given.
    private(set) var tasks: [Task<Void, Never>] = []
    /// The app.
    private let model: AppModel

    /// Start reading keys.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - messageWindow: The message window it is; `nil` for the main window.
    init(_ model: AppModel, messageWindow: UUID? = nil) {
        self.model = model
        marker.frame = NSRect(x: 0, y: 0, width: 100, height: 50)
        window.contentView?.addSubview(marker)
        marker.addSubview(text)
        monitor.window = window
        monitor.keepKeys(of: model) { messageWindow.map(MailWindow.message) ?? model.mainWindow }
        monitor.isSuspended = {
            messageWindow.map { model.suspendsShortcuts(in: .message($0)) } ?? model.suspendsWindowShortcuts
        }
        monitor.quickReplyOwnsTyping = { model.quickReplyOwnsTyping }
        monitor.quickReplyKey = { model.handleQuickReplyKey($0) }
        monitor.start(
            perform: { [weak self] in self?.tasks.append(model.start($0)) }, leaveSearch: {}, searchKey: { _ in false },
            tabKey: { model.handleTabKey($0) }, threadKey: { _ in false })
    }

    /// Type letters, none of which reaches a text by itself.
    ///
    /// - Parameter letters: The letters.
    func type(_ letters: String) throws {
        for letter in letters {
            try KeyPresses.press(String(letter), keyCode: letter == "#" ? kVK_ANSI_3 : kVK_ANSI_E, in: window)
        }
    }

    /// Whether a chord with Command goes no further than the window's keys.
    ///
    /// - Parameter letter: Its letter.
    /// - Returns: `false` when the menus and the text get it.
    func isTaken(_ letter: String) throws -> Bool {
        let event: NSEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: letter,
                charactersIgnoringModifiers: letter, isARepeat: false, keyCode: 0))
        return monitor.held.keep(event) ?? false
    }

    /// Give the text the keyboard, as the reply box's of the conversation in front.
    func focusBox() throws {
        marker.editor = try XCTUnwrap(model.activeReader.quickReply).compose.id
        window.makeFirstResponder(text)
    }

    /// Wait for the commands given.
    func finish() async {
        for task in tasks {
            await task.value
        }
    }

    /// Stop.
    func close() {
        monitor.stop()
        window.close()
    }
}

/// The window of a draft with its keys, as `ComposeWindow` sets it up.
@MainActor
final class ComposeKeyWindow {
    /// The window.
    let window: NSWindow = KeyPresses.makeWindow()
    /// The draft's text.
    let text: NSTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
    /// Its monitor.
    private let monitor: ComposeKeyMonitor = ComposeKeyMonitor()

    /// Start reading keys.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - id: The draft.
    ///   - handler: Called for the keys of the window itself.
    init(_ model: AppModel, draft id: UUID, handler: @escaping @MainActor (ComposeKey) -> Bool = { _ in false }) {
        window.contentView?.addSubview(text)
        monitor.window = window
        monitor.held.keepKeys(of: model.editors, in: { .compose(id) })
        monitor.start(handler: handler)
    }

    /// Stop.
    func close() {
        monitor.stop()
        window.close()
    }
}
