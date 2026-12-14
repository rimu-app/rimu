import RimuCore
import SwiftUI

/// The rule editor (Figma 367:44177; "Edit rule" 370:45151, a folder
/// account 370:44963, empty 370:45290), drawn over the Settings window like
/// Add address: a bg/overlay scrim and a 520 pt panel (padding 20/20/16/20
/// inside its 1 pt border/subtle, 16 apart, radius 12, bg/elevated, the
/// Popover shadow): the title (Headline), Name and Account, the IF and THEN
/// sections (`RuleEditorSections`), "Apply to mail already in the Inbox"
/// with its count, then Cancel (Secondary) and Save (Primary), right-aligned
/// 8 apart. Save stays disabled until the rule is complete; Return means
/// Save when enabled, Esc means Cancel. Pop-up menus hang under their
/// buttons (`RuleEditorMenuHost`). When the panel is taller than the
/// window, the sections scroll.
struct RuleEditorDialog: View {
    /// The space kept between the panel and the window's top and bottom edges.
    private static let margin: CGFloat = 20

    /// The window model.
    let model: AppModel
    /// The editor.
    let editor: RuleEditorModel
    /// Whether the Name field has the keyboard.
    @FocusState private var nameFocused: Bool

    /// Scrim and panel, with the open menu over them.
    var body: some View {
        ZStack {
            Palette.overlay
                .contentShape(Rectangle())
                .onTapGesture {}
            ViewThatFits(in: .vertical) {
                panel(scrolls: false)
                panel(scrolls: true)
            }
            .padding(.vertical, Self.margin)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAddTraits(.isModal)
        .modifier(RuleEditorMenuHost(editor: editor))
        .onAppear { nameFocused = true }
    }

    /// The panel.
    ///
    /// - Parameter scrolls: Whether the IF and THEN sections scroll (the panel does not fit the window).
    /// - Returns: The panel.
    private func panel(scrolls: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(editor.title)
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            fields
            if scrolls {
                ScrollView(.vertical) {
                    RuleEditorSections(editor: editor, onSubmit: save)
                }
            } else {
                RuleEditorSections(editor: editor, onSubmit: save)
            }
            applyRow
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                RimuButton(title: "Cancel", kind: .secondary) { model.cancelRuleEditor() }
                    .keyboardShortcut(.cancelAction)
                RimuButton(title: "Save", kind: .primary, action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!editor.canSave)
            }
            .padding(.top, 6)
        }
        .padding(.top, 21)
        .padding(.horizontal, 21)
        .padding(.bottom, 17)
        .frame(width: Metrics.scaled(520), alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        // One shadow for the panel as a whole, not one per control inside it.
        .compositingGroup()
        .popoverShadow()
    }

    /// Name (filling) and Account (as wide as its value), 12 apart.
    private var fields: some View {
        HStack(alignment: .bottom, spacing: 12) {
            SettingsField(label: "Name") {
                TextField("", text: Binding(get: { editor.name }, set: { editor.name = $0 }))
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
                    .onSubmit(save)
            }
            VStack(alignment: .leading, spacing: 6) {
                SettingsFieldLabel(text: "Account")
                PopUpButton(
                    title: editor.account?.name ?? "", dotIndex: editor.accountIndex,
                    isOpen: editor.openMenu?.menu == .account, height: Metrics.scaled(32),
                    accessibilityName: RuleEditorMenu.account.accessibilityName
                ) { editor.toggleMenu(.account) }
                .ruleEditorMenuAnchor(.account)
            }
            .fixedSize()
        }
    }

    /// "Apply to mail already in the Inbox" (Body) 2 over the count
    /// (Caption, text/tertiary, only once known), and the toggle; padding 4/0, 10 apart.
    private var applyRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Apply to mail already in the Inbox")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(height: Metrics.scaled(18))
                if let caption = editor.countCaption {
                    Text(caption)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .frame(height: Metrics.scaled(14))
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            RimuToggle(
                isOn: Binding(get: { editor.appliesToInbox }, set: { editor.appliesToInbox = $0 }),
                label: "Apply to mail already in the Inbox")
        }
        .padding(.vertical, 4)
    }

    /// Save when enabled (Return, the Save button).
    private func save() {
        guard editor.canSave else {
            return
        }
        Task { await model.saveRuleEditor() }
    }
}
