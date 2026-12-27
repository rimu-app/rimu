import SwiftUI

/// The Figma "Sidebar item", State=Editing (413:46766): the row as a name
/// field. 28 high, radius 6, padding 5/8, bg/surface, a 2 pt inside stroke
/// of accent/default and the search field's 3 pt ring of accent/default at
/// 30 % outside; the 16 pt icon, 8 apart, then the name (Body,
/// text/primary), all of it selected when the field opens. In the label
/// tree the icon and the name are where that tree's rows have them
/// (`SidebarArrowPlace`).
///
/// Return keeps the name, Esc gives it up, and the field losing the
/// keyboard keeps it too.
struct SidebarNameField<Leading: View>: View {
    /// The name being typed.
    @Binding var text: String
    /// Changes each time the field opens on another row, so it takes the keyboard again.
    let token: Int
    /// What the field is called for assistive technology.
    let label: String
    /// Whether the field stands for a row of the label tree.
    var isInTree: Bool = false
    /// Return, or the field lost the keyboard.
    let onCommit: () -> Void
    /// Esc.
    let onCancel: () -> Void
    /// The 16 pt leading icon.
    @ViewBuilder let leading: () -> Leading

    /// Bumped to hand the field the keyboard (see `TextFieldFocuser`).
    @State private var focusToken: Int = 0
    /// Whether the field has had the keyboard: only then does losing it keep the name.
    @State private var wasEditing: Bool = false

    /// The row.
    var body: some View {
        HStack(spacing: 0) {
            if isInTree {
                SidebarArrowPlace()
            }
            leading()
                .scaleEffect(Metrics.factor)
                .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
                .padding(.trailing, isInTree ? SidebarArrowPlace.titleGap : 8)
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .tint(Palette.accent)
                .frame(height: Metrics.scaled(18))
                .onSubmit(onCommit)
                .onExitCommand(perform: onCancel)
                .background(TextFieldFocuser(token: focusToken))
                .background(TextFieldFocusObserver { editing in
                    if editing {
                        wasEditing = true
                    } else if wasEditing {
                        wasEditing = false
                        onCommit()
                    }
                })
                .accessibilityLabel(label)
        }
        .padding(.leading, isInTree ? SidebarArrowPlace.leading : 8)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .frame(height: Metrics.scaled(28))
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Palette.accent, lineWidth: 2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Palette.accent.opacity(0.3), lineWidth: 3)
                .padding(-3)
                .allowsHitTesting(false)
        }
        .onAppear { focusToken += 1 }
        .onChange(of: token) { _, _ in focusToken += 1 }
    }
}
