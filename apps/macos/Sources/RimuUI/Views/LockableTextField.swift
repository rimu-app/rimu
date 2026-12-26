import SwiftUI

/// A text field without a prompt that can be locked for a moment, such as
/// while its form is saved. Locked, it looks as before and keeps the
/// keyboard; what is typed, pasted, or set by VoiceOver is taken out again.
struct LockableTextField: View {
    /// The text.
    @Binding var text: String
    /// Whether the text stays as it is.
    let isLocked: Bool
    /// What the field got while locked: the field goes back to `text` only
    /// after its value was another one.
    @State private var refused: String?

    /// The field.
    var body: some View {
        TextField(
            "",
            text: Binding(
                get: { refused ?? text },
                set: { typed in
                    if isLocked {
                        refused = typed
                    } else {
                        text = typed
                    }
                })
        )
        .onChange(of: refused) { refused = nil }
    }
}
