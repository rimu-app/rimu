import SwiftUI

/// A server as one input, "host · port · security" (Figma "Onboarding ·
/// Manual IMAP, STARTTLS" 662:97029): the host and the port are fields as
/// wide as their text, so the row reads as one line; a click beside them
/// puts the cursor in the host.
struct ServerRow<Security: View>: View {
    /// What the server speaks ("IMAP"), for the names VoiceOver reads.
    let name: String
    /// The host.
    @Binding var host: String
    /// The port.
    @Binding var port: String
    /// The form's field with the cursor.
    let focused: FocusState<OnboardingFocus?>.Binding
    /// The host's name among the form's fields.
    let field: OnboardingFocus
    /// The security after the port: a word, or the button that chooses it.
    @ViewBuilder let security: () -> Security

    /// The three parts with a dot between them.
    var body: some View {
        HStack(spacing: 0) {
            HuggingTextField(text: $host, prompt: "imap.example.org")
                .focused(focused, equals: field)
                .help(host)
                .accessibilityLabel("\(name) server")
            Text(" · ")
                .fixedSize()
                .accessibilityHidden(true)
            HuggingTextField(text: $port, prompt: "")
                .fixedSize()
                .accessibilityLabel("\(name) port")
            Text(" · ")
                .fixedSize()
                .accessibilityHidden(true)
            security()
                .fixedSize()
                .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { focused.wrappedValue = field }
    }
}

/// A plain one-line text field as wide as its text (or its prompt while it
/// is empty), up to the room there is.
struct HuggingTextField: View {
    /// How far the field reaches past its text, over what follows: room for
    /// the next character, so the text does not scroll before the field grows.
    static let slack: CGFloat = 12

    /// The text.
    @Binding var text: String
    /// The grey text of the empty field.
    let prompt: String

    /// The text's own size, with the field over it.
    var body: some View {
        Text(text.isEmpty ? prompt : text)
            .lineLimit(1)
            .frame(minWidth: Self.slack, alignment: .leading)
            .hidden()
            .overlay {
                TextField("", text: $text, prompt: Text(prompt))
                    .padding(.trailing, -Self.slack)
            }
    }
}
