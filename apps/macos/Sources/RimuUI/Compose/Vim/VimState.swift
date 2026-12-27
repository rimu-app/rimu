import AppKit
import Observation

/// What a message's text with Vim mode shares with the views around it: the
/// mode and the keys typed so far, for the label, and who gets Esc. It
/// belongs to the draft and outlives the text views that show it.
@MainActor
@Observable
final class VimState {
    /// The mode of the text.
    private(set) var mode: VimMode = .insert
    /// The keys of a command that is not complete yet ("2d").
    private(set) var pendingKeys: String = ""
    /// The draft, for the images in copied text.
    @ObservationIgnored weak var images: (any VimImages)?
    /// Where copied and deleted text is kept.
    @ObservationIgnored let register: VimRegister
    /// The text view's side, while one shows the text with Vim mode on.
    @ObservationIgnored private weak var controller: VimController?

    /// Create the state of a draft.
    ///
    /// - Parameter register: Where copied and deleted text is kept; tests give their own.
    init(register: VimRegister = .shared) {
        self.register = register
    }

    /// Whether the text has the keyboard and Vim mode is on.
    var hasKeyboard: Bool {
        controller?.hasKeyboard ?? false
    }

    /// Whether Esc has something to end in the text: typing, a selection or
    /// a half-typed command.
    var usesEscape: Bool {
        controller.map { $0.hasKeyboard && $0.engine.usesEscape } ?? false
    }

    /// A text view shows the text now.
    ///
    /// - Parameter controller: Its side.
    func attach(_ controller: VimController) {
        self.controller = controller
    }

    /// Take over what a text view's side says; one that shows the text no more has no say.
    ///
    /// - Parameter controller: The text view's side.
    func update(from controller: VimController) {
        guard controller === self.controller else {
            return
        }
        // Setting the same value would draw the label again.
        if mode != controller.engine.mode {
            mode = controller.engine.mode
        }
        if pendingKeys != controller.engine.pendingKeys {
            pendingKeys = controller.engine.pendingKeys
        }
    }
}

/// The draft whose text Vim's keys change: it holds the files of the images in the text.
@MainActor
protocol VimImages: AnyObject {
    /// The draft's inline images among some content ids.
    ///
    /// - Parameter cids: The content ids.
    /// - Returns: The images.
    func inlineImages(cids: [String]) -> [ComposeAttachment]

    /// Give the draft the images of a text that is about to be put in.
    ///
    /// - Parameters:
    ///   - cids: The content ids in the text.
    ///   - copies: The images kept with the text.
    /// - Returns: The content ids of the images it did not have before;
    ///   `nil` when it cannot take them, so that the text is not put in either.
    func bringInlineImages(cids: [String], copies: [ComposeAttachment]) -> [String]?
}

/// The text that `y`, `d` or `c` took last, for `p` in any message.
@MainActor
final class VimRegister {
    /// The one the app's editors share.
    static let shared: VimRegister = VimRegister(clipboard: .general)

    /// The text.
    private(set) var content: VimRegisterContent?
    /// The images in the text. Their draft can be gone, or without them, when the text is put in.
    private(set) var images: [ComposeAttachment] = []
    /// Where copied text also goes.
    private let clipboard: NSPasteboard

    /// Create an empty one.
    ///
    /// - Parameter clipboard: Where copied text also goes; tests give a pasteboard of their own.
    init(clipboard: NSPasteboard) {
        self.clipboard = clipboard
    }

    /// Keep a text.
    ///
    /// - Parameters:
    ///   - content: The text.
    ///   - images: The images in it.
    ///   - copies: Whether it also goes to the clipboard.
    func keep(_ content: VimRegisterContent, images: [ComposeAttachment] = [], copies: Bool) {
        self.content = content
        self.images = images
        if copies {
            clipboard.clearContents()
            clipboard.setString(content.text, forType: .string)
        }
    }
}
