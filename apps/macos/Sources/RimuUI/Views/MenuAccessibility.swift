import SwiftUI

/// What VoiceOver is told about the app's own overlay menus and popovers
/// (the row menu, Snooze and Send Later, Sort, All tabs, From, the quick
/// reply's mode, the translation menu, the Settings pop-ups, the note
/// popovers, the Move and Label picker and the command palette). They are
/// drawn by the app, not by AppKit, so they say for themselves what a
/// native menu says. Nothing here draws anything or changes a key or a click.
@MainActor
enum MenuAccessibility {
    /// How long after a menu appears VoiceOver focus is moved into it: the
    /// elements have to exist in the accessibility tree first.
    static let focusDelay: Duration = .milliseconds(100)

    /// What is said for a menu item: its title, then the text at its right
    /// (a time, a shortcut, a detail) when it has one.
    ///
    /// - Parameters:
    ///   - title: The item's title.
    ///   - trailing: The text at its right, if any; an empty one is left out.
    /// - Returns: "Tomorrow, Mon 08:00", or the title alone.
    static func spokenTitle(_ title: String, trailing: String?) -> String {
        guard let trailing, !trailing.trimmingCharacters(in: .whitespaces).isEmpty else {
            return title
        }
        return "\(title), \(trailing)"
    }

    /// A key as a keycap shows it ("⌘↩", "e", "esc"), in words VoiceOver
    /// reads well ("Command Return", "E", "Escape").
    ///
    /// - Parameter key: The keycap's text.
    /// - Returns: The key in words, the parts separated by spaces.
    static func spokenKey(_ key: String) -> String {
        switch key.lowercased() {
        case "esc":
            return "Escape"
        case "enter":
            return "Return"
        default:
            // Deliberate fallback: any other keycap is spelled out glyph by glyph below.
            break
        }
        var words: [String] = []
        for character in key where character != " " {
            words.append(word(for: character))
        }
        return words.joined(separator: " ")
    }

    /// One glyph of a keycap in words.
    ///
    /// - Parameter character: The glyph.
    /// - Returns: Its name for a modifier or a special key; else the character, upper-cased.
    private static func word(for character: Character) -> String {
        switch character {
        case "⌘": return "Command"
        case "⇧": return "Shift"
        case "⌥": return "Option"
        case "⌃": return "Control"
        case "↩", "⏎": return "Return"
        case "⌫": return "Delete"
        case "⌦": return "Forward Delete"
        case "⎋": return "Escape"
        case "⇥": return "Tab"
        case "↑": return "Up Arrow"
        case "↓": return "Down Arrow"
        case "←": return "Left Arrow"
        case "→": return "Right Arrow"
        case "␣": return "Space"
        default:
            // Deliberate fallback: letters, digits and punctuation are read as they are.
            return String(character).uppercased()
        }
    }

    /// Say a menu item when the keyboard or the pointer highlights it; the
    /// item that loses the highlight says nothing.
    ///
    /// - Parameters:
    ///   - wasHighlighted: Whether the item was highlighted before.
    ///   - isHighlighted: Whether it is now.
    ///   - spoken: What the item says (see `spokenTitle(_:trailing:)`).
    static func announceHighlight(from wasHighlighted: Bool, to isHighlighted: Bool, spoken: String) {
        if isHighlighted && !wasHighlighted {
            Announcer.say(spoken)
        }
    }
}

/// The label and value of a Settings pop-up button: the setting's name as
/// the label and the current value as the value, as a native pop-up button
/// reads; without a name, the value is the label, as before.
struct PopUpButtonAccessibility: Equatable {
    /// What VoiceOver names the button.
    let label: String
    /// What VoiceOver reads as its value, if anything.
    let value: String?

    /// The label and value of a button.
    ///
    /// - Parameters:
    ///   - name: The setting's name ("Undo send"), if the row gave one.
    ///   - title: The value the button shows ("10 seconds").
    init(name: String?, title: String) {
        if let name {
            label = name
            value = title
        } else {
            label = title
            value = nil
        }
    }
}

/// An overlay menu or popover card as one modal group VoiceOver stays in,
/// named after the menu. A popover with no items to land on can also take
/// VoiceOver focus itself when it opens.
struct MenuCardAccessibility: ViewModifier {
    /// The menu's name ("Snooze", "Sort").
    let label: String
    /// Whether VoiceOver focus moves to the card itself when it appears
    /// (popovers without items; a menu moves it to an item instead).
    let focusesCard: Bool

    /// Whether VoiceOver focus is on the card.
    @AccessibilityFocusState private var focused: Bool

    /// The card as a named modal group.
    ///
    /// - Parameter content: The card.
    /// - Returns: The card with its accessibility.
    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isModal)
            .accessibilityFocused($focused)
            .task {
                guard focusesCard else {
                    return
                }
                try? await Task.sleep(for: MenuAccessibility.focusDelay)
                focused = true
            }
    }
}

/// One item of an overlay menu (already a button): its title as the label,
/// selected while highlighted, said aloud when the highlight reaches it,
/// optionally checked, and taking VoiceOver focus when the menu opens if it
/// is the item the menu opens on.
struct MenuItemAccessibility: ViewModifier {
    /// The item's title.
    let title: String
    /// What is said when it is highlighted (title and trailing text).
    let spoken: String
    /// Whether it is the highlighted item.
    let selected: Bool
    /// Whether it carries the menu's check (the current value).
    let checked: Bool
    /// Whether VoiceOver focus moves to it when the menu opens.
    let focusOnOpen: Bool

    /// Whether VoiceOver focus is on the item.
    @AccessibilityFocusState private var focused: Bool

    /// The item with its accessibility.
    ///
    /// - Parameter content: The item.
    /// - Returns: The item, labelled, selected while highlighted.
    func body(content: Content) -> some View {
        content
            .accessibilityLabel(title)
            .accessibilityValue(checked ? "checked" : "")
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityFocused($focused)
            .onChange(of: selected) { wasSelected, isSelected in
                MenuAccessibility.announceHighlight(from: wasSelected, to: isSelected, spoken: spoken)
            }
            .task {
                guard focusOnOpen else {
                    return
                }
                try? await Task.sleep(for: MenuAccessibility.focusDelay)
                focused = true
            }
    }
}

/// The control that opens an overlay menu or popover: when the menu
/// closes, VoiceOver focus comes back to it, as it does to a native pop-up
/// button.
struct MenuOpenerAccessibility: ViewModifier {
    /// Whether its menu is open.
    let isOpen: Bool

    /// Whether VoiceOver focus is on the control.
    @AccessibilityFocusState private var focused: Bool

    /// The control, taking VoiceOver focus back when its menu closes.
    ///
    /// - Parameter content: The control.
    /// - Returns: The control with the focus binding.
    func body(content: Content) -> some View {
        content
            .accessibilityFocused($focused)
            .onChange(of: isOpen) { wasOpen, nowOpen in
                if wasOpen && !nowOpen {
                    focused = true
                }
            }
    }
}

extension View {
    /// Make an overlay menu or popover card a named modal group (see `MenuCardAccessibility`).
    ///
    /// - Parameters:
    ///   - label: The menu's name.
    ///   - focusesCard: Whether VoiceOver focus moves to the card when it appears.
    /// - Returns: The card with its accessibility.
    func menuAccessibility(label: String, focusesCard: Bool = false) -> some View {
        modifier(MenuCardAccessibility(label: label, focusesCard: focusesCard))
    }

    /// Describe an overlay menu item (see `MenuItemAccessibility`).
    ///
    /// - Parameters:
    ///   - title: The item's title.
    ///   - trailing: The text at its right (a time, a key, a detail), said after the title.
    ///   - selected: Whether it is the highlighted item.
    ///   - checked: Whether it carries the menu's check.
    ///   - focusOnOpen: Whether VoiceOver focus moves to it when the menu opens.
    /// - Returns: The item with its accessibility.
    func menuItemAccessibility(
        title: String, trailing: String? = nil, selected: Bool, checked: Bool = false, focusOnOpen: Bool = false
    ) -> some View {
        modifier(
            MenuItemAccessibility(
                title: title, spoken: MenuAccessibility.spokenTitle(title, trailing: trailing), selected: selected,
                checked: checked, focusOnOpen: focusOnOpen))
    }

    /// Take VoiceOver focus back when this control's menu closes (see `MenuOpenerAccessibility`).
    ///
    /// - Parameter isOpen: Whether its menu is open.
    /// - Returns: The control with the focus binding.
    func menuOpenerAccessibility(isOpen: Bool) -> some View {
        modifier(MenuOpenerAccessibility(isOpen: isOpen))
    }
}
