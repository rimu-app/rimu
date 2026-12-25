import SwiftUI

/// The bar over the reading pane that finds words in the open messages
/// (Figma "53 · Missing features", "Reading view, find in message"): a 320
/// wide search field with the "esc" key, "1 of 2" (Caption, text/tertiary)
/// or "No matches", and the Previous and Next buttons, 8 apart, on
/// bg/surface with a 1 pt border/subtle line below. It pushes the pane down.
struct FindBar: View {
    /// What is found.
    let find: FindInMessageModel
    /// The pane's side padding, which the field starts at.
    let sidePadding: CGFloat
    /// Closes the bar.
    let onClose: () -> Void
    /// Whether the text field has the keyboard, as AppKit reports it.
    @State private var isFocused: Bool = false
    /// The last request for the keyboard given to the field; behind the
    /// model's when the bar appears, so that the field gets it then.
    @State private var focusToken: Int = 0

    /// The field, the count and the two buttons.
    var body: some View {
        HStack(spacing: 8) {
            field
            if let status = find.status {
                Text(status)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize()
            }
            stepButton("Previous match", rotation: .degrees(180), delta: -1)
            stepButton("Next match", rotation: .zero, delta: 1)
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
        .padding(.bottom, 9)
        .padding(.horizontal, sidePadding)
        .background(Palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in message")
        .onAppear { focusToken = find.focusRequests }
        .onChange(of: find.focusRequests) { _, requests in focusToken = requests }
        .onDisappear { find.isFieldFocused = false }
    }

    /// The search field.
    private var field: some View {
        HStack(spacing: 8) {
            IconView(.search, size: Metrics.scaled(16), color: Palette.textPrimary)
            TextField("", text: Binding(get: { find.query }, set: { find.setQuery($0) }))
                .textFieldStyle(.plain)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .background(TextFieldFocuser(token: focusToken))
                .background(TextFieldFocusObserver { focused in
                    isFocused = focused
                    find.isFieldFocused = focused
                })
                .onExitCommand(perform: onClose)
                .accessibilityLabel("Find in message")
            Keycap(text: "esc")
        }
        .searchFieldChrome(
            SearchFieldStyle(isFocused: isFocused), minWidth: Metrics.scaled(120), idealWidth: Metrics.scaled(320),
            maxWidth: Metrics.scaled(320))
    }

    /// One of the two buttons.
    ///
    /// - Parameters:
    ///   - title: Its tooltip and accessible name.
    ///   - rotation: How the chevron is turned.
    ///   - delta: Where it goes: 1 to the next match, -1 to the previous.
    /// - Returns: The button, dimmed while there is no match.
    private func stepButton(_ title: String, rotation: Angle, delta: Int) -> some View {
        IconButton(icon: .chevronDown, title: title, iconRotation: rotation) {
            Task { await find.step(by: delta) }
        }
        .disabled(!find.canStep)
    }
}
