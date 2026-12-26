import RimuCore
import SwiftUI

/// The IF and THEN sections of the rule editor (Figma 367:44294,
/// 367:44334), 16 apart, rows 30 high and 8 apart.
///
/// IF: the header "IF" (Section, text/tertiary) with the match mode pop-up
/// at the right, one row per condition (field 150, test 140, the text
/// filling, a 24 pt remove button) and the link "Add condition". THEN: the
/// header, one row per action (action 160, its label or folder filling, the
/// remove button) and "Add action". A yes/no test has no text field and an
/// action without a label or folder no value; the only row of a section has
/// no remove button.
struct RuleEditorSections: View {
    /// The editor.
    let editor: RuleEditorModel
    /// Saves the rule (Return in a text field).
    let onSubmit: () -> Void

    /// Both sections.
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    header("IF")
                    Spacer(minLength: 0)
                    PopUpButton(
                        title: RuleText.title(of: editor.mode), dotIndex: nil, isOpen: isOpen(.mode),
                        accessibilityName: RuleEditorMenu.mode.accessibilityName
                    ) { editor.toggleMenu(.mode) }
                    .ruleEditorMenuAnchor(.mode)
                }
                .frame(height: Metrics.scaled(30))
                ForEach(editor.conditions) { condition in
                    conditionRow(condition)
                }
                link("Add condition") { editor.addCondition() }
            }
            VStack(alignment: .leading, spacing: 8) {
                header("THEN")
                ForEach(editor.actions) { action in
                    actionRow(action)
                }
                link("Add action") { editor.addAction() }
            }
        }
    }

    /// Whether a menu is the open one.
    ///
    /// - Parameter menu: The menu.
    /// - Returns: `true` while it is open.
    private func isOpen(_ menu: RuleEditorMenu) -> Bool {
        editor.openMenu?.menu == menu
    }

    /// A section header: Section, text/tertiary.
    ///
    /// - Parameter title: "IF" or "THEN".
    /// - Returns: The header.
    private func header(_ title: String) -> some View {
        Text(title)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .frame(height: Metrics.scaled(14))
    }

    /// A text link under a section's rows: Body Medium, text/accent.
    ///
    /// - Parameters:
    ///   - title: "Add condition" or "Add action".
    ///   - action: What it does.
    /// - Returns: The link.
    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Typography.bodyMedium)
                .foregroundStyle(Palette.textAccent)
                .frame(height: Metrics.scaled(18))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// One condition row.
    ///
    /// - Parameter condition: The condition.
    /// - Returns: The row.
    private func conditionRow(_ condition: RuleEditorCondition) -> some View {
        HStack(spacing: 8) {
            PopUpButton(
                title: RuleText.title(of: condition.field), dotIndex: nil, isOpen: isOpen(.field(condition.id)),
                fillsWidth: true, accessibilityName: RuleEditorMenu.field(condition.id).accessibilityName
            ) { editor.toggleMenu(.field(condition.id)) }
            .frame(width: 150)
            .ruleEditorMenuAnchor(.field(condition.id))
            PopUpButton(
                title: RuleText.title(of: condition.test), dotIndex: nil, isOpen: isOpen(.test(condition.id)),
                fillsWidth: true, accessibilityName: RuleEditorMenu.test(condition.id).accessibilityName
            ) { editor.toggleMenu(.test(condition.id)) }
            .frame(width: 140)
            .ruleEditorMenuAnchor(.test(condition.id))
            if RuleText.takesText(condition.test) {
                LockableTextField(
                    text: Binding(get: { condition.text }, set: { editor.setText($0, of: condition.id) }),
                    isLocked: editor.isSaving
                )
                    .textFieldStyle(.plain)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .onSubmit(onSubmit)
                    .padding(.horizontal, 11)
                    .frame(maxWidth: .infinity)
                    .frame(height: Metrics.scaled(30))
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
            } else {
                Color.clear.frame(maxWidth: .infinity).frame(height: 1)
            }
            removeButton(shown: editor.canRemoveCondition, label: "Remove condition") {
                editor.removeCondition(condition.id)
            }
        }
        .frame(height: Metrics.scaled(30))
    }

    /// One action row.
    ///
    /// - Parameter action: The action.
    /// - Returns: The row.
    private func actionRow(_ action: RuleEditorAction) -> some View {
        HStack(spacing: 8) {
            PopUpButton(
                title: RuleText.title(of: action.kind), dotIndex: nil, isOpen: isOpen(.action(action.id)), fillsWidth: true,
                accessibilityName: RuleEditorMenu.action(action.id).accessibilityName
            ) { editor.toggleMenu(.action(action.id)) }
            .frame(width: 160)
            .ruleEditorMenuAnchor(.action(action.id))
            if RuleText.takesMailbox(action.kind) {
                PopUpButton(
                    title: editor.mailboxTitle(action.mailboxID) ?? "", dotIndex: nil,
                    isOpen: isOpen(.mailbox(action.id)), icon: editor.mailboxIcon, fillsWidth: true,
                    accessibilityName: RuleEditorMenu.mailbox(action.id).accessibilityName
                ) { editor.toggleMenu(.mailbox(action.id)) }
                .frame(maxWidth: .infinity)
                .ruleEditorMenuAnchor(.mailbox(action.id))
            } else {
                Color.clear.frame(maxWidth: .infinity).frame(height: 1)
            }
            removeButton(shown: editor.canRemoveAction, label: "Remove action") {
                editor.removeAction(action.id)
            }
        }
        .frame(height: Metrics.scaled(30))
    }

    /// A row's remove button: a 14 pt icon/x (text/secondary) in a 24 pt
    /// square; an empty square of the same size for the only row of a section.
    ///
    /// - Parameters:
    ///   - shown: Whether the row can be removed.
    ///   - label: The accessible label.
    ///   - action: Removes the row.
    /// - Returns: The button or the empty square.
    @ViewBuilder
    private func removeButton(shown: Bool, label: String, action: @escaping () -> Void) -> some View {
        if shown {
            Button(action: action) {
                IconView(.x, size: Metrics.scaled(14), color: Palette.textSecondary)
                    .frame(width: Metrics.scaled(24), height: Metrics.scaled(24))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
        } else {
            Color.clear.frame(width: Metrics.scaled(24), height: Metrics.scaled(24))
        }
    }
}
