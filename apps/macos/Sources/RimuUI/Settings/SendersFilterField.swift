import AppKit
import SwiftUI

/// The "Filter senders" field over a list of senders ("ALWAYS LOAD FOR" in
/// Remote content, "BLOCKED SENDERS" in Rules; Figma
/// "Search field" 5:78 at 616x32): icon/search and the text field;
/// idle (5:64) bg/inset with the placeholder in text/tertiary and no keycap,
/// focused (5:71) bg/surface with the accent outline and ring and an "esc"
/// keycap. Filters as you type; Esc clears the text, a second Esc leaves the field.
struct SendersFilterField: View {
    /// The typed text, held by the list's model.
    @Binding var text: String
    /// Bumped to give the field the keyboard (development snapshots).
    var focusToken: Int = 0
    /// Whether the text field has the keyboard, as AppKit reports it.
    @State private var isFocused: Bool = false

    /// Icon, text field and, while focused, the "esc" keycap.
    var body: some View {
        HStack(spacing: 8) {
            IconView(.search, color: Palette.textTertiary)
            TextField("", text: $text, prompt: Text("Filter senders").foregroundStyle(Palette.textTertiary))
                .textFieldStyle(.plain)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .background(TextFieldFocuser(token: focusToken))
                .background(TextFieldFocusObserver { isFocused = $0 })
                .onExitCommand(perform: escape)
                .accessibilityLabel("Filter senders")
            if isFocused {
                Keycap(text: style.keycap)
            }
        }
        .searchFieldChrome(style, maxWidth: .infinity)
    }

    /// The look for the current focus state.
    private var style: SearchFieldStyle {
        SearchFieldStyle(isFocused: isFocused)
    }

    /// Esc: clear the typed text, or leave the field when nothing is typed.
    private func escape() {
        switch SenderFilter.escape(query: text) {
        case .clearText:
            text = ""
        case .leaveField:
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }
}
