import AppKit

/// A formatting action for the editor to apply, sent by the compose toolbar
/// through `ComposeModel.formatRequest`. Each request has a new id, so the
/// same action can be asked for twice in a row.
public struct MarkdownFormatRequest: Equatable, Sendable {
    /// The action.
    public let format: MarkdownFormat
    /// The request's number, counted up by the model.
    public let id: Int

    /// Create a request.
    ///
    /// - Parameters:
    ///   - format: The action.
    ///   - id: The request's number.
    public init(format: MarkdownFormat, id: Int) {
        self.format = format
        self.id = id
    }
}

extension MarkdownFormat {
    /// The action's name: the button's accessible title and the Undo menu's wording.
    public var title: String {
        switch self {
        case .bold: return "Bold"
        case .italic: return "Italic"
        case .strikethrough: return "Strikethrough"
        case .code: return "Code"
        case .heading: return "Heading"
        case .quote: return "Quote"
        case .bulletedList: return "Bulleted List"
        case .numberedList: return "Numbered List"
        case .link: return "Link"
        case .table: return "Insert Table"
        }
    }

    /// The letter that, with Command, runs the action while the editor has
    /// the keyboard; `nil` for actions without a shortcut.
    public var shortcutKey: Character? {
        switch self {
        case .bold: return "b"
        case .italic: return "i"
        case .link: return "k"
        case .strikethrough, .code, .heading, .quote, .bulletedList, .numberedList, .table: return nil
        }
    }

    /// The tooltip: the name, with the shortcut where there is one ("Bold (⌘B)").
    public var tooltip: String {
        guard let key = shortcutKey else {
            return title
        }
        return "\(title) (⌘\(String(key).uppercased()))"
    }

    /// The action's icon in the toolbar.
    public var icon: Icon {
        switch self {
        case .bold: return .bold
        case .italic: return .italic
        case .strikethrough: return .strikethrough
        case .code: return .code
        case .heading: return .heading
        case .quote: return .quote
        case .bulletedList: return .listBulleted
        case .numberedList: return .listNumbered
        case .link: return .link
        case .table: return .table
        }
    }

    /// The action for a key press: Command alone with the action's letter.
    ///
    /// - Parameters:
    ///   - characters: The event's characters, with and ignoring modifiers
    ///     (on a non-Latin layout only one of them is the Latin letter).
    ///   - modifiers: The device-independent modifiers.
    /// - Returns: The action, or `nil` for every other key.
    public static func forShortcut(characters: [String?], modifiers: NSEvent.ModifierFlags) -> MarkdownFormat? {
        guard modifiers.intersection([.command, .shift, .option, .control]) == [.command] else {
            return nil
        }
        let typed: [String] = characters.compactMap { $0?.lowercased() }
        return allCases.first { format in
            guard let key = format.shortcutKey else {
                return false
            }
            return typed.contains(String(key))
        }
    }
}
